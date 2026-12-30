import Foundation
import MyCoderCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Что нужно одному сетевому запросу стрима: сессия, тело и база прошлых
/// частей ответа, к которой дописывается новый текст.
struct StreamAttemptInput {
    let session: URLSession
    let request: URLRequest
    let contextBytes: Int
    let baseContent: String
    let baseReasoning: String
    let baseUsage: UsageCapture?
    let updateInterval: TimeInterval
    let authorizeDispatch: DirectRequestDispatch.Authorization?
    let onDispatchStarted: (@Sendable () -> Void)?
    var usageRecorder: DirectAttemptUsageRecorder?
    var diagnostics: StreamDiagnostics.Sink = .live
    var diagnosticFacts: OrdinaryAttemptDiagnostics.RequestFacts?
    var diagnosticDispatchReason: OrdinaryAttemptDiagnostics.DispatchReason?
    var ordinaryPhysical: OrdinaryPhysicalStreamAttempt?
}

/// Настройки сторожа тишины одного запроса (книга, п. 1.3): порог карточки,
/// часы, сигнал «переподключить сейчас» и подписчики UI.
struct StreamSilenceWatch {
    let minutes: Int
    let clock: StreamSilenceClock
    let reconnectSignal: StreamReconnectSignal?
    let onSilence: (@MainActor (String?) -> Void)?
    let onSilenceCard: (@MainActor (String) -> Void)?
    var diagnostics: StreamDiagnostics.Sink = .live
}

extension DirectChatStreamer {
    /// Один сетевой запрос под присмотром сторожа тишины. Сторож запущен с
    /// самого начала, ещё до заголовков ответа: «нет ни байта» видно и тогда,
    /// когда провайдер не ответил вовсе.
    /// - Input: запрос, бокс попытки, настройки сторожа, подписчик текста.
    /// - Output: нет; итог (текст, отказ HTTP, флаги) остаётся в боксе.
    /// - What: гонит чтение и сторожа параллельно; первый закончивший
    ///   останавливает второго. Сторож заканчивает только броском
    ///   `StreamInterruption.reconnectRequested` по кнопке «переподключить».
    /// - Dependencies: `performAttempt`, `watchSilence`, task group.
    static func runWatchedAttempt(
        _ input: StreamAttemptInput,
        box: StreamAttemptBox,
        watch: StreamSilenceWatch,
        onConsole: (@MainActor (String) -> Void)?,
        onUpdate: @escaping @MainActor (DirectChatStreamUpdate) -> Void
    ) async throws {
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await performAttempt(input, box: box, onUpdate: onUpdate)
                }
                group.addTask {
                    try await watchSilence(box: box, watch: watch)
                }
                _ = try await group.next()
                group.cancelAll()
            }
            try Task.checkCancellation()
        } catch {
            await logAttemptEnd(box, error: error, onConsole: onConsole, diagnostics: input.diagnostics)
            throw error
        }
        await logAttemptEnd(box, error: nil, onConsole: onConsole, diagnostics: input.diagnostics)
    }

    /// - Input: состояние завершившейся попытки, ошибка чтения и консоль чата.
    /// - Output: одна строка на запрос, включая отмену до заголовков.
    /// - What: не подменяет время последнего байта моментом открытия запроса,
    ///   не выводит тело ошибки, адрес или заголовки авторизации.
    /// - Dependencies: StreamAttemptBox, StreamSilenceLogic, StreamDiagnostics.
    private static func logAttemptEnd(_ box: StreamAttemptBox, error: Error?,
                                      onConsole: (@MainActor (String) -> Void)?,
                                      diagnostics: StreamDiagnostics.Sink) async {
        let reason: String
        if Task.isCancelled || error is CancellationError {
            reason = L.t("Cancelled by user")
        } else if let failure = box.httpFailure {
            reason = "HTTP \(failure.status)"
        } else if box.streamError != nil {
            reason = L.t("SSE error")
        } else if box.reconnectRequested {
            reason = L.t("Reconnect requested by user")
        } else if let error {
            let code = (error as NSError).code
            reason = error is URLError ? "URLError \(code)" : L.t("Stream read error")
        } else if !box.sawDataLine, let fallback = box.fallbackResult(contextBytes: 0),
                  DirectStreamRecoveryPolicy.hasUsablePayload(fallback) {
            reason = "EOF (JSON)"
        } else {
            reason = StreamSilenceLogic.endReason(done: box.sawDone, finishReason: box.finishReason,
                                                  cancelled: false)
        }
        let line: String
        if let activity = box.lastReceivedAt {
            line = L.t("Stream ended: %@ · last byte %@", reason, activity.ISO8601Format())
        } else {
            line = L.t("Stream ended: %@ · no bytes received", reason)
        }
        diagnostics.log("[STREAM] " + line)
        await onConsole?(line)
    }

    /// Открывает соединение и читает ответ одного запроса.
    /// - Input: запрос, бокс попытки, подписчик текста.
    /// - Output: нет; ответ не 2xx сохраняется в боксе как `StreamHTTPFailure`
    ///   (вместе с меткой Retry-After), SSE — в аккумуляторе бокса.
    /// - What: отмечает приход заголовков, читает тело ошибки целиком или
    ///   SSE-строки построчно.
    /// - Dependencies: `URLSession.bytes`, `ModelRotationLogic.retryAfterHeader`,
    ///   `readStream`.
    static func performAttempt(
        _ input: StreamAttemptInput,
        box: StreamAttemptBox,
        onUpdate: @escaping @MainActor (DirectChatStreamUpdate) -> Void
    ) async throws {
        if let physical = input.ordinaryPhysical {
            try await claimOrdinaryPhysical(input, physical: physical)
        } else {
            try await DirectRequestDispatch.check(input.authorizeDispatch)
        }
        let attemptID = UUID()
        input.onDispatchStarted?()
        let startedAt = input.usageRecorder.map { _ in Date() }
        var readCompletedNormally = false
        var observedStatus: Int?
        var observedFailure: OrdinaryAttemptDiagnostics.Failure?
        defer {
            if let recorder = input.usageRecorder, let startedAt {
                recorder.finishStream(startedAt: startedAt, box: box,
                                      readCompletedNormally: readCompletedNormally, id: attemptID)
            }
            if let facts = input.diagnosticFacts {
                let receipt = DirectAttemptDiagnosticTelemetry.stream(
                    box: box, status: observedStatus, failure: observedFailure,
                    readCompleted: readCompletedNormally, cancelled: Task.isCancelled)
                DirectAttemptDiagnosticTelemetry.log(receipt, facts: facts, id: attemptID, transport: .stream,
                    dispatchReason: input.diagnosticDispatchReason, sink: input.diagnostics)
            }
        }
        do {
            let (bytes, response) = try await input.session.bytes(for: input.request)
            guard let http = response as? HTTPURLResponse else {
                throw DirectChatError.transport("No response from \(input.request.url?.absoluteString ?? "")")
            }
            observedStatus = http.statusCode
            await input.ordinaryPhysical?.observeHTTPStatus(http.statusCode)
            box.markResponded(task: bytes.task)
            guard (200..<300).contains(http.statusCode) else {
                var errorData = Data()
                for try await byte in bytes {
                    errorData.append(byte)
                }
                // Only complete physical bytes before diagnostic decoration can classify overflow.
                let overflow = await input.ordinaryPhysical?.observeHTTPFailure(status: http.statusCode, rawBody: errorData)
                var text = String(data: errorData, encoding: .utf8) ?? ""
                observedFailure = overflow.map(OrdinaryAttemptDiagnostics.Failure.contextOverflow)
                    ?? .http(status: http.statusCode, body: text)
                // Ротация моделей читает, когда кончится лимит (Retry-After и т.п.).
                let headers = http.allHeaderFields.reduce(into: [String: String]()) { $0["\($1.key)"] = "\($1.value)" }
                if let reset = ModelRotationLogic.retryAfterHeader(headers) {
                    text += "\n\(ModelRotationLogic.retryAfterMarker) \(reset)]"
                }
                box.recordHTTPFailure(StreamHTTPFailure(status: http.statusCode, body: text,
                                                         diagnosticFailure: observedFailure))
                readCompletedNormally = true
                return
            }
            try await readStream(bytes: bytes, box: box, input: input, onUpdate: onUpdate)
            readCompletedNormally = true
        } catch {
            observedFailure = DirectAttemptDiagnosticTelemetry.failure(for: error)
            throw error
        }
    }

    /// - Input: actual request and the ordinary one-POST capability.
    /// - Output: validated exact-body claim with the final host authorization.
    /// - What: do not start URLSession on stale/changed bytes.
    /// - Dependencies: OrdinaryPhysicalStreamAttempt.
    private static func claimOrdinaryPhysical(_ input: StreamAttemptInput,
                                              physical: OrdinaryPhysicalStreamAttempt) async throws {
        guard let body = input.request.httpBody else { throw OrdinaryCompactionInterrupted() }
        try await physical.claim(actualBody: body, url: input.request.url, authorizeDispatch: input.authorizeDispatch)
    }

    /// Читает SSE-строки одного сетевого запроса и складывает их в `box`.
    /// - Input: поток байтов, бокс попытки, база прошлых частей и интервал
    ///   обновления из `input`, подписчик текста.
    /// - Output: нет; прогресс уходит в `onUpdate`, итог остаётся в боксе.
    /// - What: каждая строка (и keep-alive) обновляет часы сокета, строка с
    ///   новым содержимым — ещё и часы модели; UI обновляется не чаще интервала.
    /// - Dependencies: `StreamAttemptBox.ingest`, `StreamDiagnostics`.
    static func readStream(
        bytes: URLSession.AsyncBytes,
        box: StreamAttemptBox,
        input: StreamAttemptInput,
        onUpdate: @escaping @MainActor (DirectChatStreamUpdate) -> Void
    ) async throws {
        var lastEmit = Date.distantPast
        var sawTool = false
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            if input.diagnostics.isEnabled() {
                input.diagnostics.log(StreamDiagnostics.directStreamLineMetadata(bytes: line.utf8.count))
            }
            guard let update = box.ingest(line, contextBytes: input.contextBytes) else { continue }
            if input.diagnostics.isEnabled() {
                input.diagnostics.log("[UPDATE] content+=\(update.content.count) reasoning+=\(update.reasoning.count) usage=\(update.usage.map { "\($0.totalTokens)" } ?? "nil")")
            }
            let now = Date()
            let firstTool = !sawTool && (!update.nativeCalls.isEmpty || update.content.contains("```tool"))
            if firstTool || now.timeIntervalSince(lastEmit) >= input.updateInterval {
                if firstTool { sawTool = true }
                lastEmit = now
                let combined = DirectChatStreamUpdate(
                    content: input.baseContent + update.content,
                    reasoning: input.baseReasoning.isEmpty
                        ? update.reasoning : input.baseReasoning + update.reasoning,
                    usage: update.usage ?? input.baseUsage,
                    nativeCalls: update.nativeCalls
                )
                await MainActor.run { onUpdate(combined) }
            }
        }
    }

    /// Сторожевые «часы тишины» (п. 1.3): на каждом шаге часов меряет тишину
    /// сокета и тишину модели и публикует статус. Три случая:
    /// keep-alive без текста — статус «модель молчит», без карточки;
    /// ни байта — статус «нет данных», после N минут карточка; ход не
    /// завершается ни там, ни там. Обрыв сокета сторож не ловит — его видит
    /// чтение, и переподключение не ждёт решения по карточке.
    /// - Input: бокс попытки, настройки сторожа.
    /// - Output: нет; бросает `StreamInterruption.reconnectRequested`, когда
    ///   пользователь нажал «переподключить сейчас».
    /// - What: публикует статус только при изменении, карточку — один раз за
    ///   попытку; при отмене группы тихо выходит.
    /// - Dependencies: `StreamSilenceLogic.snapshot`, `StreamSilenceClock`,
    ///   `StreamReconnectSignal`.
    static func watchSilence(box: StreamAttemptBox, watch: StreamSilenceWatch) async throws {
        var lastStatus: String?
        while true {
            do {
                try await watch.clock.tick()
            } catch {
                // Группа отменила сторож после конца потока — тихо выходим,
                // не превращая нормальный конец в CancellationError.
                return
            }
            if Task.isCancelled { return }
            let snapshot = box.silenceSnapshot(at: watch.clock.now(), minutes: watch.minutes)
            if snapshot.statusText != lastStatus {
                lastStatus = snapshot.statusText
                let text = lastStatus
                await MainActor.run { watch.onSilence?(text) }
            }
            if snapshot.promptsReconnect, box.markPrompted() {
                let message = L.t("The connection has been silent for %@: keep waiting or reconnect now?",
                                  StreamSilenceLogic.formatElapsed(snapshot.elapsed))
                watch.diagnostics.log("[SILENCE] " + message)
                await MainActor.run { watch.onSilenceCard?(message) }
            }
            if watch.reconnectSignal?.consume() == true {
                box.requestReconnect()
                throw StreamInterruption.reconnectRequested
            }
        }
    }
}
