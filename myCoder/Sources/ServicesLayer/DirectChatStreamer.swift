import Foundation
import MyCoderCore
import MyCoderStorage
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Диагностика потока (метаданные SSE, обновления, итерации агента).
/// Файловые записи Direct о запросах и строках потока не содержат адресов,
/// заголовков или тел; просмотр сырого ответа в интерфейсе не меняется.
/// Включается в настройках (General) или переменной окружения
/// `MYCODER_LOG_SSE=1` для отладки без UI; пишет в
/// `~/.mycoder/logs/diagnostics/` через общий `LogFile` с ротацией и
/// маскированием секретов (книга, п. 5.3).
package enum StreamDiagnostics {
    /// One per-stream sink; constructing the live default does not read settings.
    package struct Sink: Sendable {
        package let isEnabled: @Sendable () -> Bool
        package let log: @Sendable (String) -> Void

        /// - Input: diagnostic enable and write functions.
        /// - Output: a sink used only to report stream diagnostics.
        /// - What: keeps the same live diagnostic path or an isolated test recorder.
        /// - Dependencies: none.
        package init(isEnabled: @escaping @Sendable () -> Bool,
                     log: @escaping @Sendable (String) -> Void) {
            self.isEnabled = isEnabled
            self.log = log
        }

        package static let live = Sink(isEnabled: { StreamDiagnostics.isEnabled },
                                       log: { StreamDiagnostics.log($0) })
    }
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

    /// - Input: byte count of the encoded request body.
    /// - Output: POST method and count, with no URL, headers or body text.
    /// - What: builds the metadata-only Direct request file trace.
    /// - Dependencies: none.
    package static func directRequestMetadata(bodyBytes: Int) -> String {
        "[REQ] POST bodyBytes=\(bodyBytes)"
    }

    /// - Input: UTF-8 byte count of one received stream line.
    /// - Output: SSE line count without response content.
    /// - What: builds the file trace without changing the line passed to the decoder.
    /// - Dependencies: none.
    package static func directStreamLineMetadata(bytes: Int) -> String {
        "[SSE] lineBytes=\(bytes)"
    }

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

    /// Накопленные, ещё не исполнимые аргументы в порядке индексов SSE.
    package let nativeCalls: [NativeToolCall]
    package let cutByOutputLimit: Bool

    package init(content: String, reasoning: String, usage: UsageCapture? = nil,
                 nativeCalls: [NativeToolCall] = [], cutByOutputLimit: Bool = false) {
        self.nativeCalls = nativeCalls
        self.cutByOutputLimit = cutByOutputLimit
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

    /// - Input: URL, лимит, явная сессия и при необходимости отдельная очередь прокси.
    /// - Output: сессия для запроса и выбранный прокси, если он есть.
    /// - What: явная сессия в приоритете; иначе прокси из списка или прямая сессия.
    /// - Dependencies: ModelProxyRotation, URLSessionConfiguration, URLSession.
    static func routedSession(
        for url: URL, timeout: TimeInterval, overrideSession: URLSession?,
        rotation: ModelProxyRotation? = nil
    ) -> (URLSession, ModelProxyEndpoint?) {
        // Do not read the shared rotation when the caller supplies a session.
        if let overrideSession { return (overrideSession, nil) }
        if let routed = (rotation ?? .shared).session(
            for: url, requestTimeout: timeout, resourceTimeout: timeout) {
            return (routed.session, routed.endpoint)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        return (URLSession(configuration: config), nil)
    }

    /// Stream a chat completion. The callback receives throttled, cumulative
    /// text so the message can be redrawn while tokens arrive; the returned
    /// result is the complete answer for the turn.
    ///
    /// Поведение при обрывах (книга, п. 1.1 и 1.3): обрыв `finish_reason ==
    /// length` в тексте и открытом блоке tool продолжается запросом «continue exactly
    /// where you stopped» (не больше `maxContinuations`); закрытый сокет без
    /// `[DONE]`/`finish_reason` без прогресса переподключается с тем же запросом.
    /// В агентском режиме после неполного ответа автоматическое продолжение
    /// запрещено; неагентский текстовый стрим сохраняет прежнее поведение. Тишина
    /// не рвёт ход: при живом сокете с одними keep-alive растёт строка «модель
    /// молчит mm:ss», без единого байта — «нет данных mm:ss», а после
    /// `silenceMinutes` минут показывается карточка; ход прекращает только «Стоп».
    ///
    /// - Input: адрес и ключ провайдера, модель, сообщения, параметры вызова,
    ///   таймаут и интервал обновления, лимит продолжений и минут тишины,
    ///   часы сторожа тишины (в тестах виртуальные), инструменты, сигналы
    ///   переподключения и ручного повтора, квоты, сессия и подписчики UI.
    /// - Output: полный результат хода: текст, причина завершения,
    ///   использование и число продолжений.
    /// - What: стримит ответ, склеивает продолжения по лимиту вывода,
    ///   переподключается при обрыве и не рвёт ход по тишине.
    /// - Dependencies: `RequestRetryPolicy`, `StreamContinuationLogic`,
    ///   `QuotaGate`, `runWatchedAttempt`, `StreamSilenceClock`.
    package static func stream(
        baseURL: String,
        apiKey: String?,
        providerID requestedProviderID: String? = nil,
        model: String,
        messages: [DirectChatMessage],
        parameters: ModelCallParameters = ModelCallParameters(),
        timeout: TimeInterval = DirectChatStreamer.defaultTimeout,
        updateInterval: TimeInterval = 0.12,
        maxContinuations: Int = StreamContinuationLogic.defaultMaxContinuations,
        silenceMinutes: Int = 10,
        silenceClock: StreamSilenceClock = .live,
        tools: [ToolSchema]? = nil,
        requireValidToolStream: Bool = false,
        reconnectSignal: StreamReconnectSignal? = nil,
        retryNow: RetryNowSignal? = nil,
        retrySleep: @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep,
        quotaGate: QuotaGate?,
        quotaProviders: [CustomProvider]? = nil,
        quotaDefaults: UserDefaults = .standard,
        onQuotaWait: ((String) -> Void)? = nil,
        maxWaitSeconds: Int = 60,
        session: URLSession? = nil,
        onNotice: (@MainActor (String) -> Void)? = nil,
        onToolsRejected: (@Sendable () -> Void)? = nil,
        onSilence: (@MainActor (String?) -> Void)? = nil,
        onSilenceCard: (@MainActor (String) -> Void)? = nil,
        onConsole: (@MainActor (String) -> Void)? = nil,
        onOutputLimitWarning: (@MainActor () -> Void)? = nil,
        authorizeDispatch: DirectRequestDispatch.Authorization? = nil,
        usageRecorder: DirectAttemptUsageRecorder? = nil,
        onDispatchStarted: (@Sendable () -> Void)? = nil,
        diagnostics: StreamDiagnostics.Sink = .live,
        onUpdate: @escaping @MainActor (DirectChatStreamUpdate) -> Void
    ) async throws -> DirectChatResult {
        try await DirectRequestDispatch.check(authorizeDispatch)
        let url = DirectRequestDispatch.completionURL(baseURL)
        guard let requestURL = URL(string: url) else {
            throw DirectChatError.transport("Invalid provider URL: \(url)")
        }

        // Quota pre-flight: pick the pool key and (when limited) wait.
        let resolved = QuotaPolicyResolver.resolve(
            baseURL: baseURL, model: model, providerID: requestedProviderID, callerKey: apiKey,
            providers: quotaProviders ?? CustomProviderCatalogStore.load(defaults: quotaDefaults), defaults: quotaDefaults
        )
        guard !resolved.unavailable else { throw DirectChatError.provider("The selected provider is unavailable.") }
        let providerID = resolved.providerID ?? "provider:\(baseURL)"
        let contextBytes = messages.reduce(0) { $0 + $1.content.utf8.count }
        let effectiveKey = try await QuotaPreflight.run(
            gate: quotaGate,
            providerID: providerID,
            model: model,
            primaryKey: resolved.primaryKey,
            pool: resolved.pool,
            limits: resolved.limits,
            contextBytes: contextBytes,
            parameters: parameters,
            maxWaitSeconds: maxWaitSeconds,
            defaults: quotaDefaults,
            onWait: onQuotaWait,
            onKeyNotice: onNotice == nil ? nil : { text in
                Task { @MainActor in onNotice?(text) }
            }
        )

        let (activeSession, proxy) = routedSession(for: requestURL, timeout: timeout, overrideSession: session)

        var combinedContent = ""
        var combinedReasoning = ""
        var combinedUsage: UsageCapture?
        var allRawEvents: [String] = []
        var lastFragment = ""
        var continuationCount = 0
        var reconnectCount = 0
        var continuationFailures = 0
        // После частичного ответа (продолжение по лимиту или переподключение
        // после обрыва) повторяем только недостающую часть, на месте: иначе
        // внешний повтор начал бы ответ заново. Ошибки квоты и авторизации
        // по-прежнему обрабатывает ротация.
        /// - Input: `error` — ошибка продолжения или переподключения.
        /// - Output: нет; бросает исходную ошибку, если повторять на месте нечего.
        /// - What: при транзиентной ошибке после продолжения или обрыва делает
        ///   retry с джиттером; повторы бесконечны, прерывает только «Стоп».
        /// - Dependencies: `ModelRotationLogic`, `RequestRetryPolicy`,
        ///   `continuationCount`, `reconnectCount`.
        func retryContinuation(_ error: Error) async throws {
            try Task.checkCancellation()
            guard continuationCount > 0 || reconnectCount > 0,
                  ModelRotationLogic.classify(error) == .transient else {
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
        var combinedNativeToolProgressObserved = false

        while true {
            try Task.checkCancellation()
            var request = URLRequest(url: requestURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            if let key = effectiveKey, !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }
            request.httpBody = try DirectChatClient.requestBody(
                model: model,
                messages: currentMessages,
                parameters: activeParameters,
                stream: true,
                tools: activeTools
            ).encoded()
            if diagnostics.isEnabled() {
                diagnostics.log(StreamDiagnostics.directRequestMetadata(bodyBytes: request.httpBody?.count ?? 0))
            }

            // Один сетевой запрос (п. 1.3): чтение и сторож тишины идут
            // вместе с самого начала, ещё до заголовков ответа, — полная
            // тишина без единого байта тоже видна. Нажатие «переподключить»,
            // сделанное до этой попытки (например, по карточке, пока сокет уже
            // оборвался и шла пауза), устарело: свежий поток оно не рвёт.
            _ = reconnectSignal?.consume()
            let box = StreamAttemptBox(now: silenceClock.now, recordUsageEvents: usageRecorder != nil)
            let attemptContextBytes = currentMessages.reduce(0) { $0 + $1.content.utf8.count }
            let input = StreamAttemptInput(
                session: activeSession, request: request, contextBytes: attemptContextBytes,
                baseContent: combinedContent, baseReasoning: combinedReasoning,
                baseUsage: combinedUsage, updateInterval: updateInterval,
                authorizeDispatch: authorizeDispatch, onDispatchStarted: onDispatchStarted,
                usageRecorder: usageRecorder, diagnostics: diagnostics)
            let watch = StreamSilenceWatch(
                minutes: silenceMinutes, clock: silenceClock, reconnectSignal: reconnectSignal,
                onSilence: onSilence, onSilenceCard: onSilenceCard, diagnostics: diagnostics)
            let readCompletedNormally: Bool
            do {
                try await runWatchedAttempt(input, box: box, watch: watch, onConsole: onConsole, onUpdate: onUpdate)
                readCompletedNormally = true
            } catch let error as URLError where error.code != .cancelled && !box.responded && !box.reconnectRequested {
                // Соединение не открылось (сеть, DNS, прокси): повтор по
                // политике п. 1.2, а после частичного ответа — на месте.
                await MainActor.run { onSilence?(nil) }
                if let proxy { ModelProxyRotation.shared.markFailed(proxy) }
                try await retryContinuation(error)
                continue
            } catch {
                await MainActor.run { onSilence?(nil) }
                let interrupted = box.reconnectRequested
                    || (!Task.isCancelled && (error is URLError || error is StreamInterruption))
                guard interrupted else { throw error }
                readCompletedNormally = false
            }
            await MainActor.run { onSilence?(nil) }

            if let failure = box.httpFailure {
                if failure.status == 401 || failure.status == 403,
                   let key = effectiveKey, !key.isEmpty,
                   let rejectedProviderID = resolved.providerID {
                    // Ключ отклонён: в пул-кулдаун и повторить другим ключом
                    // (внешняя политика повторов снова пройдёт preflight).
                    ProviderKeyHealthStore.markRejected(providerID: rejectedProviderID, key: key, defaults: quotaDefaults)
                    let note = L.t("Provider rejected the API key (HTTP %@): switching to the next key from the pool",
                                   String(failure.status))
                    diagnostics.log("[KEY] " + note)
                    await MainActor.run { onNotice?(note) }
                }
                let text = failure.body
                // При ошибке размера запроса сохраняем tools и сразу уменьшаем лимит.
                let kind = ModelRotationLogic.classify(DirectChatError.http(status: failure.status, body: text))
                let oversized = kind == .oversizedRequest
                if failure.status == 400, activeTools != nil, kind == .broken {
                    activeTools = nil
                    baseMessages = TransportToolCalls.textHistory(baseMessages)
                    currentMessages = TransportToolCalls.textHistory(currentMessages)
                    onToolsRejected?()
                    let note = L.t("Provider rejected native tools (HTTP 400): falling back to text tool emulation")
                    diagnostics.log("[TOOLS] " + note)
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
                        diagnostics.log("[REQUEST] " + note)
                        await MainActor.run { onNotice?(note) }
                        continue
                    }
                    let keptNow = currentMessages.filter { $0.role != "system" }.count
                    if keptNow > ContextOverflowTrimLogic.minimumKept,
                       let trimmed = ContextOverflowTrimLogic.trim(currentMessages, keepLast: keptNow / 2) {
                        baseMessages = trimmed
                        currentMessages = trimmed
                        let note = L.t("Context is too large: trimmed earlier history and retrying")
                        diagnostics.log("[REQUEST] " + note)
                        await MainActor.run { onNotice?(note) }
                        continue
                    }
                    // Если отклонён неявный лимит сервера и историю уже
                    // нельзя сократить, задаём лимит только для этого запроса.
                    if activeParameters.maxTokens == nil {
                        activeParameters.maxTokens = 4096
                        let note = L.t("Request too big for the provider: retrying with max output tokens %@", "4096")
                        await MainActor.run { onNotice?(note) }
                        continue
                    }
                }
                try await retryContinuation(DirectChatError.http(status: failure.status, body: text))
                continue
            }

            // A provider that ignored `stream: true` sent one JSON body.
            let observedFallback = box.sawDataLine ? nil : box.fallbackResult(contextBytes: attemptContextBytes)
            let fallback = observedFallback.flatMap { part in
                DirectStreamRecoveryPolicy.hasUsablePayload(part) ? part : nil
            }
            let part = fallback ?? box.result()
            let terminal = fallback != nil || box.sawDone || box.finishReason != nil
            if DirectStreamRecoveryPolicy.refusesEmptyToolRetry(
                requiresValidToolStream: requireValidToolStream, part: observedFallback ?? part
            ) {
                throw DirectStreamContinuationRefused()
            }
            // «Переподключить сейчас» при пустом ответе — не ошибка, а
            // немедленное переподключение (ниже, как нетерминальный конец).
            let ordinaryUnterminated = requireValidToolStream && !terminal
                && box.streamError == nil && part.reportedProviderError == nil
            guard fallback != nil || !box.isEmpty || box.reconnectRequested || ordinaryUnterminated else {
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
            allRawEvents.append(contentsOf: part.rawEvents)
            combinedNativeToolProgressObserved = combinedNativeToolProgressObserved || part.nativeToolProgressObserved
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

            // A transport interruption is not an affirmative request for a new
            // tool call. Refuse an unfinished tool response before redispatch,
            // including native fragments without a complete function name.
            // Empty reconnects and clean output-limit continuation stay intact.
            if DirectStreamRecoveryPolicy.refusesToolContinuation(
                requiresValidToolStream: requireValidToolStream,
                observedNativeToolProgress: combinedNativeToolProgressObserved || !combinedToolCalls.isEmpty,
                accumulatedText: combinedContent, terminal: terminal,
                readCompletedNormally: readCompletedNormally, reconnectRequested: box.reconnectRequested,
                reportedStreamError: box.streamError != nil || part.reportedProviderError != nil
            ) {
                throw DirectStreamContinuationRefused()
            }
            if DirectStreamRecoveryPolicy.refusesPartialReplyRetry(
                requiresValidToolStream: requireValidToolStream, part: part, terminal: terminal,
                readCompletedNormally: readCompletedNormally, reconnectRequested: box.reconnectRequested
            ) {
                // Keep the last (possibly throttled) partial reply; a new request
                // could regenerate a different answer and cannot safely append to it.
                try Task.checkCancellation()
                let partial = DirectChatStreamUpdate(content: combinedContent, reasoning: combinedReasoning,
                                                     usage: combinedUsage)
                await MainActor.run { onUpdate(partial) }
                try Task.checkCancellation()
                throw DirectStreamPartialReplyInterrupted()
            }
            if !terminal {
                reconnectCount += 1
                // Agent: retry only the exact current request, never invent a new user turn.
                if !requireValidToolStream {
                    currentMessages = combinedContent.isEmpty ? baseMessages
                        : StreamContinuationLogic.continuationMessages(baseMessages, assistantPartial: combinedContent)
                }
                if box.reconnectRequested {
                    let notice = L.t("Reconnecting to the provider now (requested)")
                    diagnostics.log("[RECONNECT] " + notice)
                    await MainActor.run { onNotice?(notice) }
                } else {
                    let delay = RequestRetryPolicy.jittered(
                        RequestRetryPolicy.delayBeforeRetry(attempt: reconnectCount),
                        unit: Double.random(in: -1...1))
                    let attempt = reconnectCount
                    let report: (TimeInterval) async -> Void = { remaining in
                        let notice = L.t("Connection dropped without [DONE] — reconnecting in %@ s (attempt %@)",
                                         String(Int(remaining.rounded(.up))), String(attempt))
                        diagnostics.log("[RECONNECT] " + notice)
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
            let final = DirectChatStreamUpdate(
                content: combinedContent, reasoning: combinedReasoning, usage: combinedUsage,
                nativeCalls: combinedToolCalls, cutByOutputLimit: cut)
            if byteCount > previousBytes, combinedToolCalls.isEmpty,
               StreamContinuationLogic.shouldContinue(
                finishReason: part.finishReason,
                response: combinedContent,
                continuationCount: continuationCount,
                maxContinuations: maxContinuations
            ) {
                // Показываем обрыв и при автоматическом продолжении. Следующая
                // часть снимает отметку без промежуточного исполнения вызова.
                await MainActor.run { onUpdate(final) }
                continuationCount += 1
                lastFragment = part.content
                let line = StreamFinishDiagnostic.continuationLine(
                    providerValue: part.finishReason, phase: .continuing,
                    count: continuationCount, bytes: byteCount)
                await MainActor.run { onConsole?(line) }
                let notice = StreamContinuationLogic.noticeText(
                    continuation: continuationCount, characters: combinedContent.count)
                if diagnostics.isEnabled() {
                    diagnostics.log("[CONTINUE] \(notice)")
                }
                await MainActor.run { onNotice?(notice) }
                currentMessages = StreamContinuationLogic.continuationMessages(
                    baseMessages, assistantPartial: combinedContent)
                continue
            }

            // Always deliver the final state, even if the throttle skipped it.
            if cut || continuationCount > 0 {
                let line = StreamFinishDiagnostic.continuationLine(
                    providerValue: part.finishReason, phase: .finished(noProgress: cut && previousBytes == byteCount),
                    count: continuationCount, bytes: byteCount)
                await MainActor.run { onConsole?(line) }
            }
            if let gate = quotaGate, let usage = final.usage {
                await gate.recordUsage(
                    providerID: providerID,
                    model: model,
                    apiKey: effectiveKey,
                    tokens: usage.promptTokens + usage.completionTokens
                )
            }
            // A final [DONE] can follow an in-band error. Keep the partial
            // answer and existing outcome, but do not present that text without a warning.
            let incompleteAfterStreamError = onNotice != nil && readCompletedNormally
                && !box.reconnectRequested && box.streamError != nil
                && part.rawEvents.last == "[DONE]" && part.finishReason == nil && part.toolCalls.isEmpty
                && ProviderResponseValidationLogic.hasVisibleContent(ToolProtocolStripping.visibleText(from: part.content))
            await MainActor.run {
                onUpdate(final)
                if incompleteAfterStreamError && !Task.isCancelled {
                    onNotice?(L.t("The provider reported a stream error. The answer may be incomplete."))
                }
            }
            return DirectChatResult(
                content: combinedContent,
                reasoning: combinedReasoning.isEmpty ? nil : combinedReasoning,
                usage: combinedUsage,
                rawEvents: allRawEvents,
                finishReason: part.finishReason,
                toolCalls: combinedToolCalls,
                continuationsUsed: continuationCount,
                wireEvidence: part.wireEvidence.retainingContribution(
                    readCompleted: readCompletedNormally && !box.reconnectRequested,
                    combined: combinedContent, previousBytes: previousBytes),
                reportedProviderError: part.reportedProviderError,
                nativeToolProgressObserved: combinedNativeToolProgressObserved
            )
        }
    }
}

extension DirectChatResult.WireEvidence {
    /// - Input: physical read status, joined answer, and its length before joining the last fragment.
    /// - Output: credit only when that clean terminal actually contributed new visible bytes.
    /// - What: an empty terminal or a repeated fragment cannot credit text recovered from previous attempts.
    /// - Dependencies: ProviderResponseValidationLogic, ToolProtocolStripping.
    func retainingContribution(readCompleted: Bool, combined: String, previousBytes: Int) -> Self {
        guard self == .cleanTerminal, readCompleted, combined.utf8.count > previousBytes else {
            return .unverified
        }
        if previousBytes == 0 {
            // The turn engine already validates the full text once more for presentation.
            return ProviderResponseValidationLogic.hasVisibleContent(combined) ? self : .unverified
        }
        // Use the same complete-message projection as the chat. A status or tool
        // block can cross the read boundary, so stripping a detached tail is unsafe.
        let prior = String(decoding: combined.utf8.prefix(previousBytes), as: UTF8.self)
        let before = ToolProtocolStripping.visibleText(from: prior)
        let after = ToolProtocolStripping.visibleText(from: combined)
        guard after.utf8.starts(with: before.utf8) else { return .unverified }
        let addedVisible = String(decoding: after.utf8.dropFirst(before.utf8.count), as: UTF8.self)
        return ProviderResponseValidationLogic.hasVisibleContent(addedVisible) ? self : .unverified
    }
}
