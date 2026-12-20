import Foundation
import Synchronization
import MyCoderCore
import MyCoderStorage
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Result of a direct (OpenAI-compatible) chat call. `usage` is nil when the
/// provider did not return token accounting (e.g. local Ollama without usage).
/// `reasoning` carries the provider's thinking channel when it sends one
/// separately from the answer (`reasoning_content`, `reasoning`, `thinking`);
/// without it the UI had nothing to render and the spoiler stayed empty.
package struct DirectChatResult: Equatable {
    /// Private presentation evidence; does not affect the response payload, comparison, or retry policy.
    enum WireEvidence: Equatable, Sendable {
        case unverified
        case cleanTerminal
    }

    package let content: String
    package let reasoning: String?
    package let usage: UsageCapture?
    /// Raw SSE data payloads (or the raw JSON body for non-streaming) in
    /// server arrival order. Debug aid surfaced by the "Сырой ответ" button.
    package let rawEvents: [String]
    /// Why the provider stopped (`stop`, `length`, `tool_calls`…); nil when
    /// the provider did not say. `length` means the output limit cut the
    /// answer (live 2026-12-15: kitani defaults to 1024 tokens).
    package let finishReason: String?
    /// Нативные вызовы инструментов (книга, п. 2.1), уже склеенные по index.
    package let toolCalls: [NativeToolCall]
    /// Сколько автоматических продолжений было запрошено для этого ответа
    /// (книга, п. 1.1). 0 — ответ не обрывался лимитом вывода.
    package let continuationsUsed: Int
    let wireEvidence: WireEvidence

    package init(content: String, reasoning: String? = nil, usage: UsageCapture? = nil,
         rawEvents: [String] = [], finishReason: String? = nil,
         toolCalls: [NativeToolCall] = [], continuationsUsed: Int = 0) {
        self.init(content: content, reasoning: reasoning, usage: usage, rawEvents: rawEvents,
                  finishReason: finishReason, toolCalls: toolCalls, continuationsUsed: continuationsUsed,
                  wireEvidence: .unverified)
    }

    init(content: String, reasoning: String? = nil, usage: UsageCapture? = nil,
         rawEvents: [String] = [], finishReason: String? = nil,
         toolCalls: [NativeToolCall] = [], continuationsUsed: Int = 0, wireEvidence: WireEvidence) {
        self.content = content
        self.reasoning = reasoning
        self.usage = usage
        self.rawEvents = rawEvents
        self.finishReason = finishReason
        self.toolCalls = toolCalls
        self.continuationsUsed = continuationsUsed
        self.wireEvidence = wireEvidence
    }

    // Keep existing response equality independent of the new presentation-only signal.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content == rhs.content && lhs.reasoning == rhs.reasoning && lhs.usage == rhs.usage
            && lhs.rawEvents == rhs.rawEvents && lhs.finishReason == rhs.finishReason
            && lhs.toolCalls == rhs.toolCalls && lhs.continuationsUsed == rhs.continuationsUsed
    }
}


package protocol DirectChatTransport {
    /// POST JSON to url, return (status, body) or nil on failure.
    /// - Input: `url` — String, `headers` — [String: String], `body` — Data
    /// - Output: (Int, Data)?
    /// - What: POST JSON to url, return (status, body) or nil on failure.
    /// - Dependencies: `DirectChatClient`
    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)?
    /// GET url, return (status, body) or nil on failure.
    /// - Input: `url` — String, `headers` — [String: String]
    /// - Output: (Int, Data)?
    /// - What: GET url, return (status, body) or nil on failure.
    /// - Dependencies: `DirectChatClient`
    func get(url: String, headers: [String: String]) async -> (Int, Data)?
}

package enum DirectChatClient {
    /// Build an OpenAI /chat/completions request body. Includes per-model call
    /// parameters (temperature/max_tokens/...) when customized (Раздел 13 п.14).
    /// - Input: `model` — String, `messages` — [DirectChatMessage], `parameters` — ModelCallParameters, `stream` — Bool, `tools` — [ToolSchema]?
    /// - Output: тело запроса (объект JSON)
    /// - What: Build an OpenAI /chat/completions request body. Includes per-model call parameters (temperature/max_tokens/...) when customized (Раздел 13 п.14).
    /// - Dependencies: `DirectChatMessage`, `ToolSchema`, `ModelCallParameters`, `ModelCallParametersStore.requestFragment`
    package static func requestBody(model: String,
                           messages: [DirectChatMessage],
                           parameters: ModelCallParameters = ModelCallParameters(),
                           stream: Bool = false,
                           tools: [ToolSchema]? = nil) -> JSONValue {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "messages": .array(messages.map(messageJSON)),
            "stream": .bool(stream),
        ]
        if let tools, !tools.isEmpty {
            body["tools"] = .array(tools.map(\.json))
            body["tool_choice"] = "auto"
        }
        // OpenAI uses "system" as a message, not a body key — skip here.
        body.merge(ModelCallParametersStore.requestFragment(parameters).filter { $0.key != "system" }) { _, fragment in fragment }
        return .object(body)
    }

    /// - Input: сообщение истории.
    /// - Output: сообщение в форме `messages[i]`.
    /// - What: роль, содержимое, нативные вызовы ассистента и id вызова для роли `tool`.
    /// - Dependencies: `DirectChatMessage.serializedContent`, `NativeToolCall`.
    private static func messageJSON(_ message: DirectChatMessage) -> JSONValue {
        var entry: [String: JSONValue] = [
            "role": .string(message.role),
            "content": message.serializedContent(),
        ]
        if let calls = message.toolCalls, !calls.isEmpty {
            entry["tool_calls"] = .array(calls.map { call in
                [
                    "id": .string(call.id),
                    "type": "function",
                    "function": ["name": .string(call.name), "arguments": .string(call.arguments)],
                ]
            })
        }
        if let toolCallID = message.toolCallID {
            entry["tool_call_id"] = .string(toolCallID)
        }
        return .object(entry)
    }

    /// Extract assistant text from an OpenAI-compatible response body.
    /// Kept for any caller that only needs the text; usage-aware callers should
    /// use `parseResponse`.
    /// - Input: `data` — Data
    /// - Output: String?
    /// - What: Extract assistant text from an OpenAI-compatible response body. Kept for any caller that only needs the text; usage-aware callers should use `parseResponse`.
    /// - Dependencies: нет
    package static func parseResponseText(_ data: Data) -> String? {
        parseResponse(data)?.content
    }

    /// Parse a full OpenAI/Ollama response into text + optional usage. Usage is
    /// extracted from the top-level `usage` block (OpenAI) when present.
    /// `contextBytes` (harness-tax C1) is the outgoing initial-context size
    /// the caller already sent; it rides along on the capture for aggregation.
    /// - Input: `data` — Data, `contextBytes` — Int
    /// - Output: DirectChatResult?
    /// - What: разбирает тело в `ChatCompletionChunk`: текст из `choices[0].message`,
    ///   иначе из `message` (Ollama); размышления из сообщения или верхнего уровня.
    /// - Dependencies: `ChatCompletionChunk`, `ProviderResponseValidationLogic.hasVisibleContent`
    package static func parseResponse(_ data: Data, contextBytes: Int = 0) -> DirectChatResult? {
        let chunk: ChatCompletionChunk
        do {
            chunk = try ChatCompletionChunk.decode(data)
        } catch {
            // A decoder error may contain provider-controlled keys or values.
            AppLog.reportFailure("Parse provider response (\(data.count) bytes)", error: DirectChatError.decode)
            return nil
        }

        let choiceMessage = chunk.choices.first?.message
        let finishReason = chunk.choices.first?.finishReason ?? chunk.doneReason
        var content = choiceMessage?.plainContent
        var reasoning = choiceMessage?.reasoning
        // Ollama /api/chat style: message.content (thinking arrives as
        // `message.thinking` on reasoning models).
        if content == nil, let message = chunk.message {
            content = message.plainContent
            if reasoning == nil { reasoning = message.reasoning }
        }
        // A few gateways put the thinking channel at the top level.
        if reasoning == nil { reasoning = chunk.reasoning }
        let nativeCalls = (choiceMessage ?? chunk.message)?.toolCalls.compactMap { call -> NativeToolCall? in
            guard let name = call.name, !name.isEmpty else { return nil }
            return NativeToolCall(id: call.id ?? UUID().uuidString, name: name,
                                  arguments: call.arguments ?? "")
        } ?? []
        guard !nativeCalls.isEmpty || ProviderResponseValidationLogic.hasVisibleContent(content ?? "") else {
            return nil
        }

        return DirectChatResult(
            content: content ?? "",
            reasoning: normalizedReasoning(reasoning),
            usage: usage(from: chunk, contextBytes: contextBytes),
            finishReason: finishReason,
            toolCalls: nativeCalls,
            wireEvidence: chunk.error == nil ? .cleanTerminal : .unverified
        )
    }

    /// Providers spell the thinking channel differently and some wrap it in an
    /// array of `{type, text}` blocks. Read every known spelling; unknown
    /// shapes are ignored rather than crashing the whole response.
    /// - Input: `container` — объект сообщения или ответа.
    /// - Output: String?
    /// - What: первый непустой текст из `reasoning_content`, `reasoning`, `thinking`.
    /// - Dependencies: `ProviderReasoning.text`
    package static func reasoningText(in container: [String: JSONValue]) -> String? {
        ProviderReasoning.text(in: container)
    }

    /// - Input: reasoning или nil.
    /// - Output: trimmed-строка или nil.
    /// - What: отбрасывает пустое.
    /// - Dependencies: нет.
    private static func normalizedReasoning(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Merge reasoning blocks across agent-loop iterations. Some gateways
    /// repeat an earlier block verbatim; a repeated block is not a second
    /// thought and must not be shown twice.
    /// - Input: `chunks` — [String]
    /// - Output: String?
    /// - What: Merge reasoning blocks across agent-loop iterations. Some gateways repeat an earlier block verbatim; a repeated block is not a second thought and must not be shown twice.
    /// - Dependencies: нет
    package static func mergedReasoning(_ chunks: [String]) -> String? {
        var merged: [String] = []
        for chunk in chunks {
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, merged.last != trimmed else { continue }
            merged.append(trimmed)
        }
        return merged.isEmpty ? nil : merged.joined(separator: "\n\n")
    }

    /// - Input: `json` — разобранный ответ или чанк, `contextBytes` — Int
    /// - Output: UsageCapture?
    /// - What: то же, что `usage(from:)` для модели; не-объект — nil.
    /// - Dependencies: `ChatCompletionChunk`
    package static func usage(from json: JSONValue, contextBytes: Int = 0) -> UsageCapture? {
        ChatCompletionChunk(json: json).flatMap { usage(from: $0, contextBytes: contextBytes) }
    }

    /// - Input: `data` — тело ответа с HTTP 2xx, которое `parseResponse` не принял.
    /// - Output: ошибка для вызывающего.
    /// - What: ошибка провайдера в теле — `.provider`; содержимое из одних
    ///   пробелов — `.emptyResponse`; иначе тело не разобрано — `.decode`.
    /// - Dependencies: `ChatCompletionChunk`, `ProviderResponseValidationLogic.hasVisibleContent`
    package static func failure(forUnparsedBody data: Data) -> DirectChatError {
        let chunk: ChatCompletionChunk
        do {
            chunk = try ChatCompletionChunk.decode(data)
        } catch {
            return .decode // parseResponse уже записал ошибку разбора в лог
        }
        if let error = chunk.error { return .provider(error.message) }
        let content = chunk.choices.first?.message?.plainContent ?? chunk.message?.plainContent
        if let content, !ProviderResponseValidationLogic.hasVisibleContent(content) { return .emptyResponse }
        return .decode
    }

    /// Usage block from a response or a stream chunk. Tolerant of missing or
    /// partial fields and of string-encoded numbers some gateways emit.
    /// - Input: `chunk` — ответ или чанк, `contextBytes` — Int
    /// - Output: UsageCapture?
    /// - What: учёт без единого токена пропускается.
    /// - Dependencies: `ChatCompletionChunk`, `UsageCapture`
    package static func usage(from chunk: ChatCompletionChunk, contextBytes: Int = 0) -> UsageCapture? {
        guard let usage = chunk.usage,
              usage.promptTokens > 0 || usage.completionTokens > 0 else { return nil }
        let provider = usage.providerID ?? ""
        return UsageCapture(promptTokens: usage.promptTokens, completionTokens: usage.completionTokens,
                            costUSD: usage.costUSD, modelID: chunk.model ?? "",
                            providerID: provider.isEmpty ? "direct" : provider,
                            contextBytes: contextBytes)
    }

    /// Compose the full message list including an optional system prompt.
    /// - Input: `systemPrompt` — String?, `userText` — String, `history` — [DirectChatMessage]
    /// - Output: [DirectChatMessage]
    /// - What: Compose the full message list including an optional system prompt.
    /// - Dependencies: `DirectChatMessage`
    package static func messages(systemPrompt: String?, userText: String,
                        history: [DirectChatMessage] = []) -> [DirectChatMessage] {
        var msgs: [DirectChatMessage] = []
        if let sys = systemPrompt, !sys.isEmpty { msgs.append(DirectChatMessage(role: "system", content: sys)) }
        msgs.append(contentsOf: history)
        msgs.append(DirectChatMessage(role: "user", content: userText))
        return msgs
    }

    /// Send a chat completion and return the assistant text plus any usage the
    /// provider reported, or throws.
    ///
    /// Quota enforcement (directive 2026-11-13): before the POST the request
    /// passes `QuotaGate` (per-provider cross-chat request limit, per-model
    /// limit, per-API-key limit and token quotas). When a limit is reached the
    /// gate answers with the wait in seconds; `onQuotaWait` is called with a
    /// human-readable message (the app writes it to the chat), the call waits
    /// (bounded by `maxWaitSeconds`), then retries. The API key is resolved
    /// from the provider's pool by the gate — the key that actually runs is
    /// returned in the result. Real token usage from the response is recorded
    /// back into the gate.
    /// - Input: `baseURL` — String, `apiKey` — String?, `model` — String, `messages` — [DirectChatMessage], `parameters` — ModelCallParameters, `transport` — DirectChatTransport, `quotaGate` — QuotaGate?, `quotaProviders` — [CustomProvider], `quotaDefaults` — UserDefaults, `onQuotaWait` — ((String) -> Void)?, `maxWaitSeconds` — Int
    /// - Output: DirectChatResult
    /// - What: Send a chat completion and return the assistant text plus any usage the provider reported, or throws.
    ///   (`quotaGate` — гейт приложения, nil — без учёта квот: тесты).
    /// - Dependencies: `DirectChatMessage`, `ModelCallParameters`, `DirectChatTransport`, `URLSessionDirectChatTransport`, `QuotaGate`
    package static func send(baseURL: String,
                    apiKey: String?,
                    providerID requestedProviderID: String? = nil,
                    model: String,
                    messages: [DirectChatMessage],
                    parameters: ModelCallParameters = ModelCallParameters(),
                    tools: [ToolSchema]? = nil,
                    transport: DirectChatTransport = URLSessionDirectChatTransport(),
                    quotaGate: QuotaGate?,
                    quotaProviders: [CustomProvider]? = nil,
                    quotaDefaults: UserDefaults = .standard,
                    onQuotaWait: ((String) -> Void)? = nil,
                    maxWaitSeconds: Int = 60,
                    authorizeDispatch: DirectRequestDispatch.Authorization? = nil,
                    onDispatchStarted: (@Sendable () -> Void)? = nil) async throws -> DirectChatResult {
        try await DirectRequestDispatch.check(authorizeDispatch)
        let url = DirectRequestDispatch.completionURL(baseURL)

        // Quota pre-flight: pick the pool key and (when limited) wait.
        let resolved = QuotaPolicyResolver.resolve(
            baseURL: baseURL, model: model, providerID: requestedProviderID, callerKey: apiKey,
            providers: quotaProviders ?? CustomProviderCatalogStore.load(defaults: quotaDefaults),
            defaults: quotaDefaults
        )
        guard !resolved.unavailable else { throw DirectChatError.provider("The selected provider is unavailable.") }
        let providerID = resolved.providerID ?? "provider:\(baseURL)"
        let effectiveKey = try await QuotaPreflight.run(
            gate: quotaGate,
            providerID: providerID,
            model: model,
            primaryKey: resolved.primaryKey,
            pool: resolved.pool,
            limits: resolved.limits,
            contextBytes: messages.reduce(0) { $0 + $1.content.utf8.count },
            parameters: parameters,
            maxWaitSeconds: maxWaitSeconds,
            defaults: quotaDefaults,
            onWait: onQuotaWait
        )

        var headers = ["Content-Type": "application/json"]
        if let key = effectiveKey, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
        let data = try requestBody(model: model, messages: messages, parameters: parameters, tools: tools).encoded()
        if StreamDiagnostics.isEnabled {
            StreamDiagnostics.log(StreamDiagnostics.directRequestMetadata(bodyBytes: data.count))
        }
        try await DirectRequestDispatch.check(authorizeDispatch)
        onDispatchStarted?()
        guard let (status, respData) = await transport.post(url: url, headers: headers, body: data) else {
            throw DirectChatError.transport("No response from \(url)")
        }
        guard (200..<300).contains(status) else {
            let text = String(data: respData, encoding: .utf8) ?? ""
            throw DirectChatError.http(status: status, body: text)
        }
        // Harness-tax C1: initial-context size actually sent (text only).
        let contextBytes = messages.reduce(0) { $0 + $1.content.utf8.count }
        guard let result = parseResponse(respData, contextBytes: contextBytes) else {
            throw failure(forUnparsedBody: respData)
        }
        // Record real token usage (prompt + completion) into the gate.
        if let gate = quotaGate, let usage = result.usage {
            await gate.recordUsage(
                providerID: providerID,
                model: model,
                apiKey: effectiveKey,
                tokens: usage.promptTokens + usage.completionTokens
            )
        }
        let rawBody = String(data: respData, encoding: .utf8) ?? ""
        return DirectChatResult(content: result.content,
                                reasoning: result.reasoning,
                                usage: result.usage,
                                rawEvents: rawBody.isEmpty ? [] : [rawBody],
                                finishReason: result.finishReason,
                                toolCalls: result.toolCalls,
                                wireEvidence: result.wireEvidence)
    }
}

package enum DirectChatError: Error, Equatable, LocalizedError {
    case transport(String)
    case http(status: Int, body: String)
    case decode
    case emptyResponse
    /// Провайдер ответил HTTP 2xx, но в теле ошибка (`{"error": …}`).
    case provider(String)
    /// All configured quotas are exhausted and the wait exceeded the caller's
    /// patience; `message` is the human-readable text for the chat.
    case quotaBlocked(String)

    /// User-facing message shown in the chat when a direct send fails
    /// (audit P5 — generic localizedDescription was useless).
    package var errorDescription: String? {
        switch self {
        case .transport(let msg):
            return Self.transportDescription(msg)
        case .http(let status, let body):
            let detail = body.isEmpty ? "" : " — \(Self.diagnosticPreview(body))"
            return "Provider returned HTTP \(status)\(detail)"
        case .decode:
            return "The provider's response could not be parsed (unexpected format)."
        case .emptyResponse:
            return "The provider returned an empty response. Check the selected model and retry."
        case .provider(let message):
            return "The provider returned an error: \(Self.diagnosticPreview(message))"
        case .quotaBlocked(let message):
            return message
        }
    }

    private static let maximumDiagnosticInspectionBytes = 512 * 1024

    /// - Input: the original transport failure detail, without changing its error case.
    /// - Output: a bounded user-facing reason and the existing troubleshooting hint.
    /// - What: omits configured endpoint addresses, and masks other details before cropping.
    /// - Dependencies: `RawDiagnosticRedaction`.
    private static func transportDescription(_ detail: String) -> String {
        let prefix = "Could not reach the provider: "
        let hint = ". Check the address/port and that the server is running."
        if detail.hasPrefix("No response from ") {
            return prefix + "No response from the configured address" + hint
        }
        if detail.hasPrefix("Invalid provider URL: ") {
            return prefix + "Invalid provider URL" + hint
        }

        // The short console projection bounds the full presentation, including this wording.
        let budget = maximumDiagnosticInspectionBytes - prefix.utf8.count - hint.utf8.count
        guard detail.utf8.prefix(budget + 1).count <= budget else { return "…[masked]" }
        return prefix + String(RawDiagnosticRedaction.redact(detail).prefix(200)) + hint
    }

    /// - Input: untrusted HTTP body or provider error message.
    /// - Output: masked detail, limited to 200 visible characters.
    /// - What: masks before truncating so escaped JSON or a secret crossing
    ///   the preview boundary cannot become a partially visible value.
    ///   Oversized details are omitted rather than scanned or cut unsafely.
    /// - Dependencies: `RawDiagnosticRedaction`.
    private static func diagnosticPreview(_ detail: String) -> String {
        guard detail.utf8.prefix(maximumDiagnosticInspectionBytes + 1).count <= maximumDiagnosticInspectionBytes else {
            return "…[masked]"
        }
        return String(RawDiagnosticRedaction.redact(detail).prefix(200))
    }
}

/// Live transport over URLSession (cross-platform continuation bridge).
///
/// The requests are cancellable: a stopped compaction must not keep a summary
/// request alive at the provider. The cancellation handler closes the socket
/// and the completion handler resumes the continuation exactly once.
package struct URLSessionDirectChatTransport: DirectChatTransport {
    package let session: URLSession
    /// Лимиты времени — для сессии через прокси из списка (owner 2026-12-13).
    private var requestTimeout: TimeInterval = ChatNetworkTimeouts.noTimeout
    private var resourceTimeout: TimeInterval = ChatNetworkTimeouts.noTimeout
    package init(timeout: TimeInterval = ChatNetworkTimeouts.noTimeout) {
        self.init(requestTimeout: timeout, resourceTimeout: timeout)
    }

    /// - Input: готовая сессия (тесты с URLProtocol-фейком).
    /// - Output: транспорт поверх неё.
    /// - What: лимиты берутся из конфигурации сессии.
    /// - Dependencies: `URLSession`.
    package init(session: URLSession) {
        self.session = session
        self.requestTimeout = session.configuration.timeoutIntervalForRequest
        self.resourceTimeout = session.configuration.timeoutIntervalForResource
    }

    /// - Input: `requestTimeout` — idle-лимит между пакетами; `resourceTimeout` — общий лимит запроса.
    /// - Output: транспорт с двумя раздельными лимитами URLSession.
    /// - What: медленное рассуждение со стримом живёт по общему лимиту,
    ///   мёртвое соединение умирает по idle; конечный `timeout` в старом
    ///   init применялся к обоим (режет и живое рассуждение).
    /// - Dependencies: `ChatNetworkTimeouts`.
    package init(requestTimeout: TimeInterval, resourceTimeout: TimeInterval) {
        let cfg = URLSessionConfiguration.ephemeral
        // No timeout: keep waiting until the model answers or the connection
        // itself fails (user directive 2026-12-03). URLSession reports an
        // unreachable host on its own; a finite value would cut a slow model
        // mid-turn.
        cfg.timeoutIntervalForRequest = requestTimeout.isFinite ? requestTimeout : ChatNetworkTimeouts.noTimeout
        cfg.timeoutIntervalForResource = resourceTimeout.isFinite ? resourceTimeout : ChatNetworkTimeouts.noTimeout
        self.session = URLSession(configuration: cfg)
        self.requestTimeout = cfg.timeoutIntervalForRequest
        self.resourceTimeout = cfg.timeoutIntervalForResource
    }

    /// - Input: адрес запроса.
    /// - Output: сессия для запроса и прокси, если он выбран.
    /// - What: облачные модели идут по кругу через прокси из настройки,
    ///   локальные и пустой список — напрямую своей сессией.
    /// - Dependencies: `ModelProxyRotation`.
    private func routedSession(for url: URL) -> (URLSession, ModelProxyEndpoint?) {
        if let routed = ModelProxyRotation.shared.session(
            for: url, requestTimeout: requestTimeout, resourceTimeout: resourceTimeout) {
            return (routed.session, routed.endpoint)
        }
        return (session, nil)
    }

    /// Holds the running request so the cancellation handler can close it.
    /// `task` пишется из тела запроса и читается из onCancel с другого
    /// потока — доступ только под замком (Phase 4.3 аудит гонок).
    /// Ссылка на задачу под `Mutex` (книга, п. 4.2).
    private final class RequestBox: Sendable {
        private let storedTask = Mutex<URLSessionDataTask?>(nil)
        /// - Input: новая задача (set).
        /// - Output: текущая задача (get).
        /// - What: чтение и запись ссылки под замком.
        /// - Dependencies: `Mutex`.
        var task: URLSessionDataTask? {
            get { storedTask.withLock { $0 } }
            set { storedTask.withLock { $0 = newValue } }
        }
    }

    /// - Input: URL, заголовки, тело.
    /// - Output: код и данные или nil при битом URL/сети.
    /// - What: POST-запрос через URLSession.
    /// - Dependencies: `URLRequest`, `URLSession`.
    package func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        req.httpMethod = "POST"
        req.httpBody = body
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let box = RequestBox()
        let (active, proxy) = routedSession(for: u)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<(Int, Data)?, Never>) in
                let task = active.dataTask(with: req) { data, response, error in
                    guard let http = response as? HTTPURLResponse, let data = data else {
                        if let proxy, (error as? URLError)?.code != .cancelled {
                            ModelProxyRotation.shared.markFailed(proxy)
                        }
                        cont.resume(returning: nil)
                        return
                    }
                    cont.resume(returning: (http.statusCode, data))
                }
                box.task = task
                // The cancellation may have arrived before the request was
                // created — close it right away in that case.
                if Task.isCancelled { task.cancel() }
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }

    /// - Input: URL и заголовки.
    /// - Output: код и данные или nil при битом URL/сети.
    /// - What: GET-запрос через URLSession.
    /// - Dependencies: `URLRequest`, `URLSession`.
    package func get(url: String, headers: [String: String]) async -> (Int, Data)? {
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u)
        req.httpMethod = "GET"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let box = RequestBox()
        let (active, proxy) = routedSession(for: u)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<(Int, Data)?, Never>) in
                let task = active.dataTask(with: req) { data, response, error in
                    guard let http = response as? HTTPURLResponse, let data = data else {
                        if let proxy, (error as? URLError)?.code != .cancelled {
                            ModelProxyRotation.shared.markFailed(proxy)
                        }
                        cont.resume(returning: nil)
                        return
                    }
                    cont.resume(returning: (http.statusCode, data))
                }
                box.task = task
                if Task.isCancelled { task.cancel() }
                task.resume()
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}
