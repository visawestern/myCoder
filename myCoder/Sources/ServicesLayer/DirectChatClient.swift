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

    package init(content: String, reasoning: String? = nil, usage: UsageCapture? = nil,
         rawEvents: [String] = [], finishReason: String? = nil,
         toolCalls: [NativeToolCall] = [], continuationsUsed: Int = 0) {
        self.content = content
        self.reasoning = reasoning
        self.usage = usage
        self.rawEvents = rawEvents
        self.finishReason = finishReason
        self.toolCalls = toolCalls
        self.continuationsUsed = continuationsUsed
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
    /// - Input: `model` — String, `messages` — [DirectChatMessage], `parameters` — ModelCallParameters, `stream` — Bool, `tools` — [[String: Any]]?
    /// - Output: [String: Any]
    /// - What: Build an OpenAI /chat/completions request body. Includes per-model call parameters (temperature/max_tokens/...) when customized (Раздел 13 п.14).
    /// - Dependencies: `DirectChatMessage`, `ModelCallParameters`, `ModelCallParametersStore.requestFragment`
    package static func requestBody(model: String,
                           messages: [DirectChatMessage],
                           parameters: ModelCallParameters = ModelCallParameters(),
                           stream: Bool = false,
                           tools: [[String: Any]]? = nil) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "messages": messages.map { message -> [String: Any] in
                var entry: [String: Any] = [
                    "role": message.role,
                    "content": message.serializedContent(),
                ]
                if let calls = message.toolCalls, !calls.isEmpty {
                    entry["tool_calls"] = calls.map { call in
                        [
                            "id": call.id,
                            "type": "function",
                            "function": ["name": call.name, "arguments": call.arguments],
                        ]
                    }
                }
                if let toolCallID = message.toolCallID {
                    entry["tool_call_id"] = toolCallID
                }
                return entry
            },
            "stream": stream
        ]
        if let tools, !tools.isEmpty {
            body["tools"] = tools
            body["tool_choice"] = "auto"
        }
        for (k, v) in ModelCallParametersStore.requestFragment(parameters) {
            // OpenAI uses "system" as a message, not a body key — skip here.
            if k == "system" { continue }
            body[k] = v
        }
        return body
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
    /// - What: Parse a full OpenAI/Ollama response into text + optional usage. Usage is extracted from the top-level `usage` block (OpenAI) when present. `contextBytes` (harness-tax C1) is the outgoing initial-context size the caller already sent; it rides along on the capture for aggregation.
    /// - Dependencies: `DirectChatResult`, `JSONSerialization.jsonObject`, `ProviderResponseValidationLogic.hasVisibleContent`
    package static func parseResponse(_ data: Data, contextBytes: Int = 0) -> DirectChatResult? {
        // Не-JSON тело (HTML-страница ошибки шлюза и т. п.) раньше исчезало молча.
        guard let json = AppLog.attempt(
            "Parse provider response (\(data.count) bytes): \(String(decoding: data.prefix(300), as: UTF8.self))",
            { try JSONSerialization.jsonObject(with: data) }
        ) as? [String: Any] else { return nil }

        var content: String?
        var reasoning: String?
        let finishReason = ((json["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String)
            ?? (json["done_reason"] as? String)
        // OpenAI: choices[0].message.content
        if let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any] {
            content = message["content"] as? String
            reasoning = reasoningText(in: message)
        }
        // Ollama /api/chat style: message.content (thinking arrives as
        // `message.thinking` on reasoning models).
        if content == nil, let message = json["message"] as? [String: Any] {
            content = message["content"] as? String
            if reasoning == nil { reasoning = reasoningText(in: message) }
        }
        // A few gateways put the thinking channel at the top level.
        if reasoning == nil { reasoning = reasoningText(in: json) }
        guard let content,
              ProviderResponseValidationLogic.hasVisibleContent(content) else { return nil }

        let usage = Self.extractUsage(from: json, contextBytes: contextBytes)
        return DirectChatResult(
            content: content,
            reasoning: normalizedReasoning(reasoning),
            usage: usage,
            finishReason: finishReason
        )
    }

    /// Providers spell the thinking channel differently and some wrap it in an
    /// array of `{type, text}` blocks. Read every known spelling; unknown
    /// shapes are ignored rather than crashing the whole response.
    /// - Input: `container` — [String: Any]
    /// - Output: String?
    /// - What: Providers spell the thinking channel differently and some wrap it in an array of `{type, text}` blocks. Read every known spelling; unknown shapes are ignored rather than crashing the whole response.
    /// - Dependencies: нет
    package static func reasoningText(in container: [String: Any]) -> String? {
        for key in ["reasoning_content", "reasoning", "thinking"] {
            if let text = reasoningValue(container[key]), !text.isEmpty { return text }
        }
        return nil
    }

    /// Some providers send the thinking channel as a list of detail records
    /// (OpenAI Responses-style `reasoning_details`, e.g. mercury-3's
    /// `[{type: "reasoning.encrypted", data: "mrt1_v1_…", format: "mercury-v1", …}]`).
    /// The `data` field is an opaque per-turn reference/token, not the text —
    /// there is nothing readable to show. Per user directive (2026-10-31):
    /// reasoning is displayed ONLY when it is real plain text; otherwise it is
    /// hidden entirely (no placeholder summary).
    /// - Input: `raw` — Any?
    /// - Output: String?
    /// - What: Some providers send the thinking channel as a list of detail records (OpenAI Responses-style `reasoning_details`, e.g. mercury-3's `[{type: "reasoning.encrypted", data: "mrt1_v1_…", format: "mercury-v1", …}]`). The `data` field is an opaque per-turn reference/token, not the text — there is nothing readable to show. Per user directive (2026-10-31): reasoning is displayed ONLY when it is real plain text; otherwise it is hidden entirely (no placeholder summary).
    /// - Dependencies: нет
    private static func reasoningValue(_ raw: Any?) -> String? {
        if let text = raw as? String { return text }
        if let dict = raw as? [String: Any] {
            for key in ["text", "content", "summary"] {
                if let text = dict[key] as? String, !text.isEmpty { return text }
            }
            return nil
        }
        if let array = raw as? [Any] {
            var chunks: [String] = []
            for item in array {
                guard let text = reasoningValue(item), !text.isEmpty else { continue }
                if !chunks.contains(text) { chunks.append(text) }
            }
            return chunks.isEmpty ? nil : chunks.joined(separator: "\n\n")
        }
        return nil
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

    /// Read the top-level `usage` block. Tolerant of missing/partial fields and
    /// string-encoded numbers some gateways emit.
    /// - Input: `data` — Data
    /// - Output: Bool
    /// - What: Read the top-level `usage` block. Tolerant of missing/partial fields and string-encoded numbers some gateways emit.
    /// - Dependencies: `JSONSerialization.jsonObject`, `ProviderResponseValidationLogic.hasVisibleContent`
    private static func responseContainsBlankAssistantContent(_ data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false } // best-effort: probe after parseResponse, which already logged a parse error
        if let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let content = message["content"] as? String {
            return !ProviderResponseValidationLogic.hasVisibleContent(content)
        }
        if let message = json["message"] as? [String: Any],
           let content = message["content"] as? String {
            return !ProviderResponseValidationLogic.hasVisibleContent(content)
        }
        return false
    }

    /// Usage block from a response or a stream chunk. Internal so the
    /// streaming client can read the final `usage` event of an SSE stream.
    /// - Input: `json` — [String: Any], `contextBytes` — Int
    /// - Output: UsageCapture?
    /// - What: Usage block from a response or a stream chunk. Internal so the streaming client can read the final `usage` event of an SSE stream.
    /// - Dependencies: `UsageCapture`
    package static func usage(from json: [String: Any], contextBytes: Int = 0) -> UsageCapture? {
        extractUsage(from: json, contextBytes: contextBytes)
    }

    /// - Input: JSON ответа и размер контекста.
    /// - Output: usage или nil.
    /// - What: читает токены и стоимость из `usage`.
    /// - Dependencies: `intValue`, `doubleValue`, `UsageCapture`.
    private static func extractUsage(from json: [String: Any], contextBytes: Int = 0) -> UsageCapture? {
        guard let usage = json["usage"] as? [String: Any] else { return nil }
        let prompt = intValue(usage["prompt_tokens"])
        let completion = intValue(usage["completion_tokens"])
        let cost = doubleValue(usage["cost_usd"]) ?? doubleValue(usage["cost"])
        let model = stringValue(json["model"])
        let provider = stringValue(usage["provider_id"])
        // Skip a usage block that carried no token accounting at all.
        guard prompt > 0 || completion > 0 else { return nil }
        return UsageCapture(promptTokens: prompt, completionTokens: completion,
                            costUSD: cost, modelID: model, providerID: provider.isEmpty ? "direct" : provider,
                            contextBytes: contextBytes)
    }

    /// - Input: произвольное значение.
    /// - Output: Int (0, если не распознано).
    /// - What: приводит Int/Int64/Double/строку.
    /// - Dependencies: нет.
    private static func intValue(_ raw: Any?) -> Int {
        if let n = raw as? Int { return n }
        if let n = raw as? Int64 { return Int(n) }
        if let n = raw as? Double { return Int(n) }
        if let s = raw as? String, let n = Int(s) { return n }
        return 0
    }

    /// - Input: произвольное значение.
    /// - Output: Double или nil.
    /// - What: приводит Double/Int/строку.
    /// - Dependencies: нет.
    private static func doubleValue(_ raw: Any?) -> Double? {
        if let n = raw as? Double { return n }
        if let n = raw as? Int { return Double(n) }
        if let s = raw as? String, let n = Double(s) { return n }
        return nil
    }

    /// - Input: произвольное значение.
    /// - Output: строка или пустая.
    /// - What: оставляет только String.
    /// - Dependencies: нет.
    private static func stringValue(_ raw: Any?) -> String {
        if let s = raw as? String { return s }
        return ""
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
    /// - Dependencies: `DirectChatMessage`, `ModelCallParameters`, `DirectChatTransport`, `URLSessionDirectChatTransport`, `QuotaGate`, `QuotaGate.shared`
    package static func send(baseURL: String,
                    apiKey: String?,
                    model: String,
                    messages: [DirectChatMessage],
                    parameters: ModelCallParameters = ModelCallParameters(),
                    transport: DirectChatTransport = URLSessionDirectChatTransport(),
                    quotaGate: QuotaGate? = QuotaGate.shared,
                    quotaProviders: [CustomProvider] = CustomProviderCatalogStore.load(),
                    quotaDefaults: UserDefaults = .standard,
                    onQuotaWait: ((String) -> Void)? = nil,
                    maxWaitSeconds: Int = 60) async throws -> DirectChatResult {
        let url = baseURL.hasSuffix("/") ? "\(baseURL)chat/completions" : "\(baseURL)/chat/completions"

        // Quota pre-flight: pick the pool key and (when limited) wait.
        let resolved = QuotaPolicyResolver.resolve(
            baseURL: baseURL, model: model,
            providers: quotaProviders,
            defaults: quotaDefaults
        )
        let providerID = resolved.providerID ?? "provider:\(baseURL)"
        let effectiveKey = try await QuotaPreflight.run(
            gate: quotaGate,
            providerID: providerID,
            model: model,
            primaryKey: resolved.primaryKey ?? apiKey,
            pool: resolved.pool,
            limits: resolved.limits,
            contextBytes: messages.reduce(0) { $0 + $1.content.utf8.count },
            parameters: parameters,
            maxWaitSeconds: maxWaitSeconds,
            onWait: onQuotaWait
        )

        var headers = ["Content-Type": "application/json"]
        if let key = effectiveKey, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
        let body = requestBody(model: model, messages: messages, parameters: parameters)
        let data = try JSONSerialization.data(withJSONObject: body)
        if StreamDiagnostics.isEnabled {
            StreamDiagnostics.log("[REQ] \(url) body=\(String(data: data, encoding: .utf8) ?? "")")
        }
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
            if Self.responseContainsBlankAssistantContent(respData) {
                throw DirectChatError.emptyResponse
            }
            throw DirectChatError.decode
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
                                rawEvents: rawBody.isEmpty ? [] : [rawBody])
    }
}

package enum DirectChatError: Error, Equatable, LocalizedError {
    case transport(String)
    case http(status: Int, body: String)
    case decode
    case emptyResponse
    /// All configured quotas are exhausted and the wait exceeded the caller's
    /// patience; `message` is the human-readable text for the chat.
    case quotaBlocked(String)

    /// User-facing message shown in the chat when a direct send fails
    /// (audit P5 — generic localizedDescription was useless).
    package var errorDescription: String? {
        switch self {
        case .transport(let msg):
            return "Could not reach the provider: \(msg). Check the address/port and that the server is running."
        case .http(let status, let body):
            let detail = body.isEmpty ? "" : " — \(body.prefix(200))"
            return "Provider returned HTTP \(status)\(detail)"
        case .decode:
            return "The provider's response could not be parsed (unexpected format)."
        case .emptyResponse:
            return "The provider returned an empty response. Check the selected model and retry."
        case .quotaBlocked(let message):
            return message
        }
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
                        cont.resume(returning: nil); return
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
                        cont.resume(returning: nil); return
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
