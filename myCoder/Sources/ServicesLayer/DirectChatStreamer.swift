import Foundation
import MyCoderCore
import MyCoderStorage
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Диагностика сырых ответов сервера (SSE-строки, обновления, итерации
/// агента). Включается в настройках (General) или переменной окружения
/// `MYCODER_LOG_SSE=1` для отладки без UI; пишет в
/// `~/.mycoder/logs/diagnostics/` через общий `LogFile` с ротацией и
/// маскированием секретов (книга, п. 5.3).
package enum StreamDiagnostics {
    /// Канал диагностики: отдельные файлы для стрима и агентского цикла.
    package enum Channel: String {
        case sse
        case agent

        package var fileName: String { "\(rawValue).log" }
    }

    /// - Input: дом настроек и окружение процесса (в тестах подменяется).
    /// - Output: true, если диагностика включена.
    /// - What: env-переменная главнее; иначе — настройка приложения.
    /// - Dependencies: `AppSettings.load(from:)`.
    package static func diagnosticsEnabled(
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if environment["MYCODER_LOG_SSE"] == "1" {
            return true
        }
        return AppSettings.load(from: defaults).diagnosticsEnabled
    }

    /// Совместимость с прежними call-site: включена ли диагностика сейчас.
    package static var isEnabled: Bool { diagnosticsEnabled() }

    /// - Input: строка, канал, домашняя папка и дом настроек (для тестов).
    /// - Output: нет.
    /// - What: дописывает строку через `LogFile`, только когда диагностика
    ///   включена; ротация и маскирование секретов достаются от `LogFile`.
    /// - Dependencies: `diagnosticsEnabled`, `diagnosticURL`, `LogFile`.
    package static func log(_ line: String,
                            channel: Channel = .sse,
                            homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                            defaults: UserDefaults = .standard,
                            environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard diagnosticsEnabled(defaults: defaults, environment: environment) else { return }
        LogFile.append(line + "\n", to: diagnosticURL(channel: channel, homeDirectory: homeDirectory))
    }

    /// - Input: канал и домашняя папка.
    /// - Output: URL файла диагностики.
    /// - What: `~/.mycoder/logs/diagnostics/<канал>.log`.
    /// - Dependencies: `MyCoderPaths.appDir`.
    package static func diagnosticURL(channel: Channel,
                                      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        MyCoderPaths.appDir(homeDirectory: homeDirectory)
            .appendingPathComponent("logs/diagnostics", isDirectory: true)
            .appendingPathComponent(channel.fileName)
    }
}

/// One visible slice of a streaming completion.
package struct DirectChatStreamUpdate: Equatable {
    package let content: String
    package let reasoning: String
    package let usage: UsageCapture?

    package init(content: String, reasoning: String, usage: UsageCapture? = nil) {
        self.content = content
        self.reasoning = reasoning
        self.usage = usage
    }

}

package enum DirectChatStreamer {
    /// Медленная модель может не отдавать ни байта 20+ минут. Соединение
    /// закрывает сервер или пользователь кнопкой Stop, а не наш таймаут
    /// (owner directive 2026-12-03).
    package static let defaultTimeout: TimeInterval = ChatNetworkTimeouts.noTimeout

    /// Stream a chat completion. The callback receives throttled, cumulative
    /// text so the message can be redrawn while tokens arrive; the returned
    /// result is the complete answer for the turn.
    ///
    /// Поведение при обрывах (книга, п. 1.1 и 1.3): обрыв `finish_reason ==
    /// length` в тексте и открытом блоке tool продолжается запросом «continue exactly
    /// where you stopped» (не больше `maxContinuations`); закрытый сокет без
    /// `[DONE]`/`finish_reason` переподключается по политике бесконечных
    /// повторов п. 1.2 и дописывает ответ. Тишина открытого сокета не рвёт
    /// ход: растёт строка «нет данных mm:ss», после `silenceMinutes` минут
    /// показывается карточка, а ход прекращает только «Стоп».
    ///
    /// - Input: адрес и ключ провайдера, модель, сообщения, параметры вызова,
    ///   таймаут и интервал обновления, лимит продолжений и минут тишины,
    ///   инструменты, сигналы переподключения и ручного повтора, квоты,
    ///   сессия и подписчики UI.
    /// - Output: полный результат хода: текст, причина завершения,
    ///   использование и число продолжений.
    /// - What: стримит ответ, склеивает продолжения по лимиту вывода,
    ///   переподключается при обрыве и не рвёт ход по тишине.
    /// - Dependencies: `RequestRetryPolicy`, `StreamContinuationLogic`,
    ///   `QuotaGate`, `DirectChatStreamTransport`.
    package static func stream(
        baseURL: String,
        apiKey: String?,
        model: String,
        messages: [DirectChatMessage],
        parameters: ModelCallParameters = ModelCallParameters(),
        timeout: TimeInterval = DirectChatStreamer.defaultTimeout,
        updateInterval: TimeInterval = 0.12,
        maxContinuations: Int = StreamContinuationLogic.defaultMaxContinuations,
        silenceMinutes: Int = 10,
        tools: [[String: Any]]? = nil,
        reconnectSignal: StreamReconnectSignal? = nil,
        retryNow: RetryNowSignal? = nil,
        retrySleep: @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep,
        quotaGate: QuotaGate? = QuotaGate.shared,
        quotaProviders: [CustomProvider] = CustomProviderCatalogStore.load(),
        onQuotaWait: ((String) -> Void)? = nil,
        maxWaitSeconds: Int = 60,
        session: URLSession? = nil,
        onNotice: (@MainActor (String) -> Void)? = nil,
        onSilence: (@MainActor (String?) -> Void)? = nil,
        onSilenceCard: (@MainActor (String) -> Void)? = nil,
        onConsole: (@MainActor (String) -> Void)? = nil,
        onOutputLimitWarning: (@MainActor () -> Void)? = nil,
        onUpdate: @escaping @MainActor (DirectChatStreamUpdate) -> Void
    ) async throws -> DirectChatResult {
        let url = baseURL.hasSuffix("/") ? "\(baseURL)chat/completions" : "\(baseURL)/chat/completions"
        guard let requestURL = URL(string: url) else {
            throw DirectChatError.transport("Invalid provider URL: \(url)")
        }

        // Quota pre-flight: pick the pool key and (when limited) wait.
        let resolved = QuotaPolicyResolver.resolve(
            baseURL: baseURL, model: model,
            providers: quotaProviders
        )
        let providerID = resolved.providerID ?? "provider:\(baseURL)"
        let contextBytes = messages.reduce(0) { $0 + $1.content.utf8.count }
        let effectiveKey = try await QuotaPreflight.run(
            gate: quotaGate,
            providerID: providerID,
            model: model,
            primaryKey: resolved.primaryKey ?? apiKey,
            pool: resolved.pool,
            limits: resolved.limits,
            contextBytes: contextBytes,
            parameters: parameters,
            maxWaitSeconds: maxWaitSeconds,
            onWait: onQuotaWait,
            onKeyNotice: onNotice == nil ? nil : { text in
                Task { @MainActor in onNotice?(text) }
            }
        )

        let activeSession: URLSession
        var proxy: ModelProxyEndpoint?
        if let session {
            activeSession = session
        } else if let routed = ModelProxyRotation.shared.session(
            for: requestURL, requestTimeout: timeout, resourceTimeout: timeout) {
            // Список прокси из настроек (owner 2026-12-13): облачные модели
            // идут по кругу через разные прокси.
            activeSession = routed.session
            proxy = routed.endpoint
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout
            activeSession = URLSession(configuration: config)
        }

        var combinedContent = ""
        var combinedReasoning = ""
        var combinedUsage: UsageCapture?
        var allRawEvents: [String] = []
        var lastFragment = ""
        var continuationCount = 0
        var reconnectCount = 0
        var continuationFailures = 0
        // После частичного ответа повторяем только недостающую часть.
        // Ошибки квоты и авторизации по-прежнему обрабатывает ротация.
        /// - Input: `error` — ошибка продолжения.
        /// - Output: нет; бросает исходную ошибку, если продолжение невозможно.
        /// - What: при транзиентной ошибке и остатке продолжений делает retry с джиттером.
        /// - Dependencies: `ModelRotationLogic`, `RequestRetryPolicy`, `continuationCount`.
        func retryContinuation(_ error: Error) async throws {
            try Task.checkCancellation()
            guard continuationCount > 0, ModelRotationLogic.classify(error) == .transient else {
                throw error
            }
            continuationFailures += 1
            let delay = RequestRetryPolicy.jittered(
                RequestRetryPolicy.delayBeforeRetry(attempt: continuationFailures),
                unit: RequestRetryPolicy.defaultJitter())
            let notice = RetryNotice(nextAttempt: continuationFailures + 1, maxAttempts: nil,
                                     delaySeconds: delay, error: error)
            try await RequestRetryPolicy.wait(notice, retryNow: retryNow, sleep: retrySleep) { tick in
                await MainActor.run { onNotice?(tick.text) }
            }
        }
        /// База для продолжений: исходные сообщения или урезанная история.
        var baseMessages = messages
        var currentMessages = messages
        /// Параметры запроса с учётом исправлений этого хода (max_tokens).
        var activeParameters = parameters
        /// Нативные tools этого запроса; nil после отката на текстовую эмуляцию.
        var activeTools = tools
        var combinedToolCalls: [NativeToolCall] = []

        while true {
            try Task.checkCancellation()
            var request = URLRequest(url: requestURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            if let key = effectiveKey, !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            let body = DirectChatClient.requestBody(
                model: model,
                messages: currentMessages,
                parameters: activeParameters,
                stream: true,
                tools: activeTools
            )
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            if StreamDiagnostics.isEnabled {
                StreamDiagnostics.log("[REQ] \(url) body=\(String(data: request.httpBody ?? Data(), encoding: .utf8) ?? "")")
            }

            let bytes: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (bytes, response) = try await activeSession.bytes(for: request)
            } catch let error as URLError where error.code != .cancelled {
                if let proxy { ModelProxyRotation.shared.markFailed(proxy) }
                try await retryContinuation(error)
                continue
            }
            guard let http = response as? HTTPURLResponse else {
                throw DirectChatError.transport("No response from \(url)")
            }
            guard (200..<300).contains(http.statusCode) else {
                if http.statusCode == 401 || http.statusCode == 403,
                   let key = effectiveKey, !key.isEmpty,
                   let rejectedProviderID = resolved.providerID {
                    // Ключ отклонён: в пул-кулдаун и повторить другим ключом
                    // (внешняя политика повторов снова пройдёт preflight).
                    ProviderKeyHealthStore.markRejected(providerID: rejectedProviderID, key: key)
                    let note = L.t("Provider rejected the API key (HTTP %@): switching to the next key from the pool",
                                   String(http.statusCode))
                    StreamDiagnostics.log("[KEY] " + note)
                    await MainActor.run { onNotice?(note) }
                }
                var errorData = Data()
                for try await byte in bytes {
                    errorData.append(byte)
                }
                var text = String(data: errorData, encoding: .utf8) ?? ""
                // Model rotation reads when the limit ends (Retry-After and similar).
                let headers = http.allHeaderFields.reduce(into: [String: String]()) { $0["\($1.key)"] = "\($1.value)" }
                if let reset = ModelRotationLogic.retryAfterHeader(headers) {
                    text += "\n\(ModelRotationLogic.retryAfterMarker) \(reset)]"
                }
                // При ошибке размера запроса сохраняем tools и сразу уменьшаем лимит.
                let oversized = ModelRotationLogic.isOversizedRequest(text)
                if http.statusCode == 400, activeTools != nil, !oversized {
                    activeTools = nil
                    let note = L.t("Provider rejected native tools (HTTP 400): falling back to text tool emulation")
                    StreamDiagnostics.log("[TOOLS] " + note)
                    await MainActor.run { onNotice?(note) }
                    continue
                }
                // Неверный сам запрос: чиним тело (меньше max_tokens, короче
                // история) и повторяем исправленное, а не то же самое.
                if oversized {
                    if let reduced = ModelRotationLogic.reducedMaxTokens(activeParameters) {
                        activeParameters = reduced
                        let note = L.t("Request too big for the provider: retrying with max output tokens %@",
                                       String(reduced.maxTokens ?? 0))
                        StreamDiagnostics.log("[REQUEST] " + note)
                        await MainActor.run { onNotice?(note) }
                        continue
                    }
                    let keptNow = currentMessages.filter { $0.role != "system" }.count
                    if keptNow > ContextOverflowTrimLogic.minimumKept,
                       let trimmed = ContextOverflowTrimLogic.trim(currentMessages, keepLast: keptNow / 2) {
                        baseMessages = trimmed
                        currentMessages = trimmed
                        let note = L.t("Context is too large: trimmed earlier history and retrying")
                        StreamDiagnostics.log("[REQUEST] " + note)
                        await MainActor.run { onNotice?(note) }
                        continue
                    }
                }
                try await retryContinuation(DirectChatError.http(status: http.statusCode, body: text))
                continue
            }

            // One network attempt: the reader consumes SSE lines while the
            // watchdog measures silence and can abandon the wait on request.
            let box = StreamAttemptBox()
            let attemptContextBytes = currentMessages.reduce(0) { $0 + $1.content.utf8.count }
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        try await readStream(
                            bytes: bytes,
                            box: box,
                            contextBytes: attemptContextBytes,
                            baseContent: combinedContent,
                            baseReasoning: combinedReasoning,
                            baseUsage: combinedUsage,
                            updateInterval: updateInterval,
                            onUpdate: onUpdate
                        )
                    }
                    group.addTask {
                        try await watchSilence(
                            box: box,
                            silenceMinutes: silenceMinutes,
                            reconnectSignal: reconnectSignal,
                            onSilence: onSilence,
                            onSilenceCard: onSilenceCard
                        )
                    }
                    _ = try await group.next()
                    group.cancelAll()
                }
            } catch {
                await MainActor.run { onSilence?(nil) }
                let interrupted = box.reconnectRequested
                    || (!Task.isCancelled && (error is URLError || error is StreamInterruption))
                guard interrupted else { throw error }
                // Сокет закрылся/сброшен или пользователь нажал
                // «переподключить»: это временный сбой, а не конец хода.
            }
            await MainActor.run { onSilence?(nil) }

            // A provider that ignored `stream: true` sent one JSON body.
            let fallback = box.sawDataLine ? nil : box.fallbackResult(contextBytes: attemptContextBytes)
            guard fallback != nil || !box.isEmpty else {
                // The provider reported an error inside the stream: surface its
                // text (retryable like a gateway failure) instead of "empty".
                if let streamError = box.streamError {
                    try await retryContinuation(DirectChatError.http(status: 503, body: streamError))
                } else {
                    try await retryContinuation(box.sawDataLine ? DirectChatError.emptyResponse : .decode)
                }
                continue
            }

            continuationFailures = 0
            let part = fallback ?? box.result()
            allRawEvents.append(contentsOf: part.rawEvents)
            combinedUsage = part.usage ?? combinedUsage
            if !part.toolCalls.isEmpty { combinedToolCalls = part.toolCalls }
            let previousBytes = combinedContent.utf8.count
            let repeated = !lastFragment.isEmpty && part.content.utf8.elementsEqual(lastFragment.utf8)
            if !repeated {
                combinedContent = StreamContinuationLogic.stitch(existing: combinedContent, continuation: part.content)
                if let reasoning = part.reasoning, !reasoning.isEmpty {
                    combinedReasoning = StreamContinuationLogic.stitch(existing: combinedReasoning, continuation: reasoning)
                }
            }

            // EOF без [DONE] и без finish_reason = прерванный стрим.
            let terminal = fallback != nil || box.sawDone || box.finishReason != nil
            if !terminal {
                reconnectCount += 1
                let reason = StreamSilenceLogic.endReason(
                    done: box.sawDone, finishReason: box.finishReason,
                    cancelled: Task.isCancelled)
                let lastByte = StreamSilenceLogic.formatElapsed(
                    Date().timeIntervalSince(box.lastActivity))
                let consoleLine = L.t("Stream ended: %@ (last byte %@ s ago, %@ chars received)",
                                      reason, lastByte, String(combinedContent.count))
                StreamDiagnostics.log("[STREAM] " + consoleLine)
                await MainActor.run { onConsole?(consoleLine) }
                currentMessages = combinedContent.isEmpty
                    ? baseMessages
                    : StreamContinuationLogic.continuationMessages(
                        baseMessages, assistantPartial: combinedContent)
                if box.reconnectRequested {
                    let notice = L.t("Reconnecting to the provider now (requested)")
                    StreamDiagnostics.log("[RECONNECT] " + notice)
                    await MainActor.run { onNotice?(notice) }
                } else {
                    let delay = RequestRetryPolicy.jittered(
                        RequestRetryPolicy.delayBeforeRetry(attempt: reconnectCount),
                        unit: Double.random(in: -1...1))
                    let attempt = reconnectCount
                    let report: (TimeInterval) async -> Void = { remaining in
                        let notice = L.t("Connection dropped without [DONE] — reconnecting in %@ s (attempt %@)",
                                         String(Int(remaining.rounded(.up))), String(attempt))
                        StreamDiagnostics.log("[RECONNECT] " + notice)
                        await MainActor.run { onNotice?(notice) }
                    }
                    await report(delay)
                    try await RequestRetryPolicy.sleep(delay, retryNow: retryNow, sleep: retrySleep, onCountdown: report)
                }
                continue
            }

            let cut = StreamContinuationLogic.isCutByOutputLimit(finishReason: part.finishReason)
            if cut && continuationCount == 1 {
                await MainActor.run { onOutputLimitWarning?() }
            }
            let byteCount = combinedContent.utf8.count
            if byteCount > previousBytes, combinedToolCalls.isEmpty,
               StreamContinuationLogic.shouldContinue(
                finishReason: part.finishReason,
                response: combinedContent,
                continuationCount: continuationCount,
                maxContinuations: maxContinuations
            ) {
                continuationCount += 1
                lastFragment = part.content
                let line = "finish=\(part.finishReason ?? "length") continuation=\(continuationCount) bytes=\(byteCount)"
                await MainActor.run { onConsole?(line) }
                let notice = StreamContinuationLogic.noticeText(
                    continuation: continuationCount, characters: combinedContent.count)
                if StreamDiagnostics.isEnabled {
                    StreamDiagnostics.log("[CONTINUE] \(notice)")
                }
                await MainActor.run { onNotice?(notice) }
                currentMessages = StreamContinuationLogic.continuationMessages(
                    baseMessages, assistantPartial: combinedContent)
                continue
            }

            // Always deliver the final state, even if the throttle skipped it.
            if cut || continuationCount > 0 {
                let stop = cut && previousBytes == byteCount ? " no-progress" : ""
                let line = "finish=\(part.finishReason ?? "DONE") continuations=\(continuationCount) bytes=\(byteCount)\(stop)"
                await MainActor.run { onConsole?(line) }
            }
            let final = DirectChatStreamUpdate(
                content: combinedContent,
                reasoning: combinedReasoning,
                usage: combinedUsage
            )
            if let gate = quotaGate, let usage = final.usage {
                await gate.recordUsage(
                    providerID: providerID,
                    model: model,
                    apiKey: effectiveKey,
                    tokens: usage.promptTokens + usage.completionTokens
                )
            }
            await MainActor.run { onUpdate(final) }
            return DirectChatResult(
                content: combinedContent,
                reasoning: combinedReasoning.isEmpty ? nil : combinedReasoning,
                usage: combinedUsage,
                rawEvents: allRawEvents,
                finishReason: part.finishReason,
                toolCalls: combinedToolCalls,
                continuationsUsed: continuationCount
            )
        }
    }

    /// Читает SSE-строки одного сетевого запроса и складывает их в `box`.
    /// Input: поток байтов, общий бокс, базовый текст прошлых частей.
    /// Output: ничего; прогресс уходит в `onUpdate`, итог остаётся в боксе.
    /// - Input: `bytes` — URLSession.AsyncBytes, `box` — StreamAttemptBox, `contextBytes` — Int, `baseContent` — String, `baseReasoning` — String, `baseUsage` — UsageCapture?, `updateInterval` — TimeInterval, `onUpdate` — @escaping @MainActor (DirectChatStreamUpdate) -> Void
    /// - Output: нет
    /// - What: Читает SSE-строки одного сетевого запроса и складывает их в `box`.
    /// - Dependencies: `URLSession`, `AsyncBytes`, `StreamAttemptBox`, `UsageCapture`, `TimeInterval`, `DirectChatStreamUpdate`
    private static func readStream(
        bytes: URLSession.AsyncBytes,
        box: StreamAttemptBox,
        contextBytes: Int,
        baseContent: String,
        baseReasoning: String,
        baseUsage: UsageCapture?,
        updateInterval: TimeInterval,
        onUpdate: @escaping @MainActor (DirectChatStreamUpdate) -> Void
    ) async throws {
        var lastEmit = Date.distantPast
        for try await line in bytes.lines {
            if Task.isCancelled { throw CancellationError() }
            if StreamDiagnostics.isEnabled {
                StreamDiagnostics.log("[SSE] " + line)
            }
            guard let update = box.ingest(line, contextBytes: contextBytes) else { continue }
            if StreamDiagnostics.isEnabled {
                StreamDiagnostics.log("[UPDATE] content+=\(update.content.count) reasoning+=\(update.reasoning.count) usage=\(update.usage.map { "\($0.totalTokens)" } ?? "nil")")
            }
            let now = Date()
            if now.timeIntervalSince(lastEmit) >= updateInterval {
                lastEmit = now
                let combined = DirectChatStreamUpdate(
                    content: baseContent + update.content,
                    reasoning: baseReasoning.isEmpty ? update.reasoning : baseReasoning + update.reasoning,
                    usage: update.usage ?? baseUsage
                )
                await MainActor.run { onUpdate(combined) }
            }
        }
    }

    /// Сторожевые «часы тишины»: пока открыт сокет, каждые полсекунды меряет
    /// время с последнего байта (keep-alive `: ping` его сбрасывает, потому что
    /// считается любая пришедшая строка), публикует статус и после N минут
    /// показывает карточку. Ход не завершает — только сообщает.
    /// - Input: `box` — StreamAttemptBox, `silenceMinutes` — Int, `reconnectSignal` — StreamReconnectSignal?, `onSilence` — (@MainActor (String?) -> Void)?, `onSilenceCard` — (@MainActor (String) -> Void)?
    /// - Output: нет
    /// - What: Сторожевые «часы тишины»: пока открыт сокет, каждые полсекунды меряет время с последнего байта (keep-alive `: ping` его сбрасывает, потому что считается любая пришедшая строка), публикует статус и после N минут показывает карточку. Ход не завершает — только сообщает.
    /// - Dependencies: `StreamAttemptBox`, `StreamReconnectSignal`, `StreamSilenceLogic.snapshot`, `The`, `StreamSilenceLogic.formatElapsed`, `StreamInterruption.reconnectRequested`
    private static func watchSilence(
        box: StreamAttemptBox,
        silenceMinutes: Int,
        reconnectSignal: StreamReconnectSignal?,
        onSilence: (@MainActor (String?) -> Void)?,
        onSilenceCard: (@MainActor (String) -> Void)?
    ) async throws {
        var lastStatus: String?
        while true {
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                // Группа отменила сторож после конца потока — тихо выходим,
                // не превращая нормальный конец в CancellationError.
                return
            }
            let snapshot = StreamSilenceLogic.snapshot(
                lastByte: box.lastActivity, now: Date(), silenceMinutes: silenceMinutes)
            if snapshot.statusText != lastStatus {
                lastStatus = snapshot.statusText
                let text = lastStatus
                await MainActor.run { onSilence?(text) }
            }
            if snapshot.promptsReconnect, box.markPrompted() {
                let message = L.t("The connection has been silent for %@: keep waiting or reconnect now?",
                                  StreamSilenceLogic.formatElapsed(snapshot.elapsed))
                await MainActor.run { onSilenceCard?(message) }
            }
            if reconnectSignal?.consume() == true {
                box.requestReconnect()
                throw StreamInterruption.reconnectRequested
            }
        }
    }
}
