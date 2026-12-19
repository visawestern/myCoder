import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Errors from the local OpenCode headless server (verified live against
/// `opencode serve` 1.18.29: POST /session → POST /session/:id/message).
package enum OpenCodeServeError: Error, Equatable, LocalizedError {
    case transport(String)
    case unauthorized
    case http(status: Int, body: String)
    case decode
    case emptyResponse

    package var errorDescription: String? {
        switch self {
        case .transport(let msg):
            return "Could not reach the local OpenCode server: \(msg). Start it with `opencode serve --port 4096`."
        case .unauthorized:
            return "The local OpenCode server requires basic auth (HTTP 401). Set the username/password on the OpenCode local provider — the same password as OPENCODE_SERVER_PASSWORD."
        case .http(let status, let body):
            let detail = body.isEmpty ? "" : " — \(body.prefix(200))"
            return "Local OpenCode server returned HTTP \(status)\(detail)"
        case .decode:
            return "The local OpenCode server response could not be parsed (unexpected format)."
        case .emptyResponse:
            return "The local OpenCode server returned no text."
        }
    }
}

/// In-memory map from myCoder chat id → opencode serve session id (OC-3).
/// Follow-up turns reuse the server-side session so context carries over.
/// Process-local only (documented follow-up: persist per project DB).
/// Словарь под `Mutex` (книга, п. 4.2): класс `Sendable` без `@unchecked`.
package final class OpenCodeServeSessionStore: Sendable {

    package init() {}
    package static let shared = OpenCodeServeSessionStore()
    private let map = Mutex<[String: String]>([:])

    /// - Input: id чата myCoder.
    /// - Output: id сессии opencode serve или nil.
    /// - What: чтение под замком.
    /// - Dependencies: `Mutex`.
    package func sessionID(for chatID: String) -> String? {
        map.withLock { $0[chatID] }
    }

    /// - Input: id сессии serve и id чата.
    /// - Output: нет.
    /// - What: запоминает соответствие под замком.
    /// - Dependencies: `Mutex`.
    package func remember(sessionID: String, for chatID: String) {
        map.withLock { $0[chatID] = sessionID }
    }

    /// - Input: id чата.
    /// - Output: нет.
    /// - What: забывает соответствие под замком.
    /// - Dependencies: `Mutex`.
    package func forget(chatID: String) {
        map.withLock { _ = $0.removeValue(forKey: chatID) }
    }
}

/// Thin client for a user-run `opencode serve` (their own OAuth identity —
/// the only path that passes the upstream free-tier gate; anonymous header
/// tricks are gated server-side, probed live 2026-10-13).
/// Transport-injected for tests; production passes URLSession-backed transport.
package enum OpenCodeServeClient {
    package struct SendResult: Equatable {
        package let content: String
        package let sessionID: String

        package init(content: String, sessionID: String) {
            self.content = content
            self.sessionID = sessionID
        }

    }

    /// - Input: база URL.
    /// - Output: URL `/session`.
    /// - What: аккуратно склеивает со слэшем.
    /// - Dependencies: нет.
    package static func sessionURL(baseURL: String) -> String {
        baseURL.hasSuffix("/") ? "\(baseURL)session" : "\(baseURL)/session"
    }

    /// - Input: база и id сессии.
    /// - Output: URL сообщений сессии.
    /// - What: убирает хвостовой слэш и добавляет путь.
    /// - Dependencies: нет.
    package static func messageURL(baseURL: String, sessionID: String) -> String {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        return "\(base)/session/\(sessionID)/message"
    }

    /// - Input: модель, текст, провайдер.
    /// - Output: JSON-тело сообщения.
    /// - What: собирает model и parts с текстовой частью.
    /// - Dependencies: нет.
    package static func messageBody(modelID: String, text: String, providerID: String = "opencode") -> [String: Any] {
        [
            "model": ["providerID": providerID, "modelID": modelID],
            "parts": [["type": "text", "text": text]],
        ]
    }

    /// - Input: JSON-ответ.
    /// - Output: id сессии или nil.
    /// - What: читает поле `id`, отбрасывая пустое.
    /// - Dependencies: `JSONSerialization`.
    package static func extractSessionID(from data: Data) -> String? {
        guard let json = AppLog.attempt(
            "Parse serve session reply: \(String(decoding: data.prefix(300), as: UTF8.self))",
            { try JSONSerialization.jsonObject(with: data) }
        ) as? [String: Any],
              let id = json["id"] as? String, !id.isEmpty else { return nil }
        return id
    }

    /// Join all text parts; tool/step parts are skipped (same contract as the
    /// chat UI: only vendor-produced content completes a turn).
    /// - Input: `data` — Data
    /// - Output: String?
    /// - What: Join all text parts; tool/step parts are skipped (same contract as the chat UI: only vendor-produced content completes a turn).
    /// - Dependencies: `JSONSerialization.jsonObject`
    package static func extractText(from data: Data) -> String? {
        guard let json = AppLog.attempt(
            "Parse serve message reply: \(String(decoding: data.prefix(300), as: UTF8.self))",
            { try JSONSerialization.jsonObject(with: data) }
        ) as? [String: Any],
              let parts = json["parts"] as? [[String: Any]] else { return nil }
        let text = parts.compactMap { part -> String? in
            guard part["type"] as? String == "text" else { return nil }
            return part["text"] as? String
        }.joined()
        return text.isEmpty ? nil : text
    }

    /// - Input: адрес и JSON-заголовки, известная сессия, текст и транспорт.
    /// - Output: повторно используемый идентификатор сессии.
    /// - What: создаёт сессию один раз до повторов отправки сообщения.
    /// - Dependencies: sessionURL, extractSessionID.
    static func resolveSession(baseURL: String, headers: [String: String], sessionID: String?,
                               text: String, transport: DirectChatTransport) async throws -> String {
        if let sessionID, !sessionID.isEmpty { return sessionID }
        let body = try JSONSerialization.data(withJSONObject: ["title": String(text.prefix(60))])
        guard let (status, data) = await transport.post(url: sessionURL(baseURL: baseURL), headers: headers, body: body) else {
            throw OpenCodeServeError.transport("No response from \(baseURL)")
        }
        guard status != 401 else { throw OpenCodeServeError.unauthorized }
        guard (200..<300).contains(status), let id = extractSessionID(from: data) else {
            throw OpenCodeServeError.http(status: status, body: String(data: data, encoding: .utf8) ?? "")
        }
        return id
    }

    /// Send one turn: create a session unless `sessionID` is given, post the
    /// message, return the model text + the session to reuse.
    /// - Input: `baseURL` — String, `headers` — [String: String], `modelID` — String, `text` — String, `providerID` — String, `sessionID` — String?, `messageID` — String?, `transport` — DirectChatTransport
    /// - Output: SendResult
    /// - What: Send one turn: create a session unless `sessionID` is given, post the message, return the model text + the session to reuse.
    /// - Dependencies: `DirectChatTransport`, `URLSessionDirectChatTransport`, `SendResult`, `Content`, `Type`, `JSONSerialization.data`
    package static func send(baseURL: String,
                     headers: [String: String],
                     modelID: String,
                     text: String,
                     providerID: String = "opencode",
                     sessionID: String? = nil,
                     messageID: String? = nil,
                     transport: DirectChatTransport = URLSessionDirectChatTransport()) async throws -> SendResult {
        // The serve API speaks JSON; transports leave Content-Type unset.
        var jsonHeaders = headers
        jsonHeaders["Content-Type"] = "application/json"
        let sid = try await resolveSession(baseURL: baseURL, headers: jsonHeaders,
                                           sessionID: sessionID, text: text, transport: transport)
        try Task.checkCancellation()
        var message = messageBody(modelID: modelID, text: text, providerID: providerID)
        message["messageID"] = messageID
        let msgBody = try JSONSerialization.data(withJSONObject: message)
        guard let (status, data) = await transport.post(url: messageURL(baseURL: baseURL, sessionID: sid), headers: jsonHeaders, body: msgBody) else {
            throw OpenCodeServeError.transport("No response from \(baseURL)")
        }
        guard status != 401 else { throw OpenCodeServeError.unauthorized }
        guard (200..<300).contains(status) else {
            throw OpenCodeServeError.http(status: status, body: String(data: data, encoding: .utf8) ?? "")
        }
        guard let content = extractText(from: data),
              ProviderResponseValidationLogic.hasVisibleContent(content) else {
            throw OpenCodeServeError.emptyResponse
        }
        return SendResult(content: content, sessionID: sid)
    }

    // MARK: - SSE streaming (prompt_async + /event)

    /// - Input: база и id сессии.
    /// - Output: URL `prompt_async`.
    /// - What: склеивает путь без двойного слэша.
    /// - Dependencies: нет.
    package static func promptAsyncURL(baseURL: String, sessionID: String) -> String {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        return "\(base)/session/\(sessionID)/prompt_async"
    }

    /// - Input: база.
    /// - Output: URL `/event`.
    /// - What: убирает хвостовой слэш и добавляет путь.
    /// - Dependencies: нет.
    package static func eventURL(baseURL: String) -> String {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        return "\(base)/event"
    }

    /// - Input: база и id сессии.
    /// - Output: URL списка сообщений.
    /// - What: делегирует `messageURL`.
    /// - Dependencies: `messageURL`.
    package static func messageListURL(baseURL: String, sessionID: String) -> String {
        messageURL(baseURL: baseURL, sessionID: sessionID)
    }

    /// Best-effort recovery when the SSE stream dies after prompt_async was
    /// accepted: re-sending would duplicate the user message, so read back
    /// the latest assistant text instead. Returns nil when unavailable —
    /// the caller then falls back to the blocking send.
    /// - Input: `baseURL` — String, `headers` — [String: String], `sessionID` — String, `transport` — DirectChatTransport
    /// - Output: String?
    /// - What: Best-effort recovery when the SSE stream dies after prompt_async was accepted: re-sending would duplicate the user message, so read back the latest assistant text instead. Returns nil when unavailable — the caller then falls back to the blocking send.
    /// - Dependencies: `DirectChatTransport`, `URLSessionDirectChatTransport`, `JSONSerialization.jsonObject`
    package static func fetchLastAssistantText(baseURL: String,
                                       headers: [String: String],
                                       sessionID: String,
                                       transport: DirectChatTransport = URLSessionDirectChatTransport()) async -> String? {
        guard let (status, data) = await transport.get(url: messageListURL(baseURL: baseURL, sessionID: sessionID), headers: headers),
              (200..<300).contains(status),
              let list = AppLog.attempt(
                  "Parse serve message list: \(String(decoding: data.prefix(300), as: UTF8.self))",
                  { try JSONSerialization.jsonObject(with: data) }
              ) as? [[String: Any]] else {
            return nil
        }
        for entry in list.reversed() {
            guard let info = entry["info"] as? [String: Any],
                  info["role"] as? String == "assistant",
                  let parts = entry["parts"] as? [[String: Any]] else { continue }
            let text = parts.compactMap { part -> String? in
                guard part["type"] as? String == "text" else { return nil }
                return part["text"] as? String
            }.joined()
            if !text.isEmpty { return text }
        }
        return nil
    }

    /// Parse one SSE line from the serve `/event` stream. Returns nil for
    /// comments, heartbeats, and unrelated event types.
    /// - Input: `line` — String
    /// - Output: OpenCodeStreamEvent?
    /// - What: Parse one SSE line from the serve `/event` stream. Returns nil for comments, heartbeats, and unrelated event types.
    /// - Dependencies: `OpenCodeStreamEvent`, `JSONSerialization.jsonObject`, `toolEvent`
    package static func parseStreamEvent(_ line: String) -> OpenCodeStreamEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let json = String(line.dropFirst("data:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !json.isEmpty, // пустой data-кадр — не ошибка разбора
              let data = json.data(using: .utf8),
              let obj = AppLog.attempt("Parse serve event: \(json.prefix(300))", {
                  try JSONSerialization.jsonObject(with: data)
              }) as? [String: Any],
              let type = obj["type"] as? String,
              let props = obj["properties"] as? [String: Any] else { return nil }
        let outerID = props["sessionID"] as? String
        if type == "message.part.updated" {
            guard let part = props["part"] as? [String: Any],
                  let sid = part["sessionID"] as? String ?? outerID,
                  outerID == nil || outerID == sid else { return nil }
            return toolEvent(part, sessionID: sid)
        }
        if type == "message.updated" {
            guard let info = props["info"] as? [String: Any],
                  info["role"] as? String == "assistant",
                  info["finish"] as? String == "length",
                  let sid = info["sessionID"] as? String ?? outerID,
                  outerID == nil || outerID == sid else { return nil }
            return .outputLimit(sessionID: sid)
        }
        guard let sessionID = outerID else { return nil }
        switch type {
        case "message.part.delta":
            guard let messageID = props["messageID"] as? String,
                  props["field"] as? String == "text",
                  let delta = props["delta"] as? String else { return nil }
            return .delta(sessionID: sessionID, messageID: messageID, text: delta)
        case "session.idle":
            return .idle(sessionID: sessionID)
        default:
            return nil
        }
    }

    /// - Input: часть сообщения serve и проверенный идентификатор сессии.
    /// - Output: снимок аргументов вызова или сигнал закрытия карточки по его идентификатору.
    /// - What: пока input ещё пуст, показывает незавершённый JSON из state.raw.
    /// - Dependencies: PlanQuestionLogic.parseOpenCodeToolPart, NativeToolCall.
    private static func toolEvent(_ part: [String: Any], sessionID: String) -> OpenCodeStreamEvent? {
        guard let parsed = PlanQuestionLogic.parseOpenCodeToolPart(part),
              let id = parsed.callID, !id.isEmpty else { return nil }
        guard parsed.isPending else { return .tool(sessionID: sessionID, id: id, call: nil) }
        let state = part["state"] as? [String: Any]
        let raw = state?["raw"] as? String ?? ""
        let arguments = parsed.argsJSON == "{}" && !raw.isEmpty ? raw : parsed.argsJSON
        let call = NativeToolCall(id: id, name: parsed.toolName, arguments: arguments)
        return .tool(sessionID: sessionID, id: id, call: call)
    }

    /// Stream one turn: prompt_async, then text and tool updates for our session until
    /// its `session.idle`. Returns the serve session id plus the live event
    /// stream. Deltas from other sessions are ignored; a stream that ends
    /// with zero deltas throws `.emptyResponse` so the caller can fall back
    /// to the blocking `send`.
    /// - Input: `baseURL` — String, `headers` — [String: String], `modelID` — String, `text` — String, `providerID` — String, `sessionID` — String?, `messageID` — String?, `transport` — DirectChatTransport, `events` — OpenCodeEventSource
    /// - Output: (String, AsyncThrowingStream<StreamEvent, Error>)
    /// - What: Отбирает события своей сессии до idle. Снимки инструментов не считаются текстовым ответом.
    /// - Dependencies: `DirectChatTransport`, `URLSessionDirectChatTransport`, `OpenCodeEventSource`, `URLSessionEventSource`, `AsyncThrowingStream`, `StreamEvent`
    package static func streamSend(baseURL: String,
                           headers: [String: String],
                           modelID: String,
                           text: String,
                           providerID: String = "opencode",
                           sessionID: String? = nil,
                           messageID: String? = nil,
                           transport: DirectChatTransport = URLSessionDirectChatTransport(),
                           events: OpenCodeEventSource = URLSessionEventSource()) async throws -> (String, AsyncThrowingStream<StreamEvent, Error>) {
        var jsonHeaders = headers
        jsonHeaders["Content-Type"] = "application/json"
        let sid = try await resolveSession(baseURL: baseURL, headers: jsonHeaders,
                                           sessionID: sessionID, text: text, transport: transport)
        try Task.checkCancellation()
        var message = messageBody(modelID: modelID, text: text, providerID: providerID)
        message["messageID"] = messageID
        let msgBody = try JSONSerialization.data(withJSONObject: message)
        guard let (status, data) = await transport.post(url: promptAsyncURL(baseURL: baseURL, sessionID: sid), headers: jsonHeaders, body: msgBody) else {
            throw OpenCodeServeError.transport("No response from \(baseURL)")
        }
        guard status != 401 else { throw OpenCodeServeError.unauthorized }
        guard (200..<300).contains(status) else {
            throw OpenCodeServeError.http(status: status, body: String(data: data, encoding: .utf8) ?? "")
        }
        let stream = AsyncThrowingStream<StreamEvent, Error> { continuation in
            let task = Task {
                do {
                    var emitted = 0
                    for try await line in events.lines(url: eventURL(baseURL: baseURL), headers: headers) {
                        guard let event = parseStreamEvent(line) else { continue }
                        switch event {
                        case .delta(let dsid, _, let deltaText) where dsid == sid:
                            guard !deltaText.isEmpty else { continue }
                            emitted += 1
                            continuation.yield(.content(deltaText))
                        case .tool(let tsid, let id, let call) where tsid == sid:
                            continuation.yield(.tool(id: id, call: call))
                        case .outputLimit(let lsid) where lsid == sid:
                            continuation.yield(.outputLimit)
                        case .idle(let isid) where isid == sid:
                            continuation.finish()
                            return
                        default:
                            continue
                        }
                    }
                    // В режиме восстановления неполный EOF не равен session.idle.
                    if emitted == 0 || messageID != nil {
                        continuation.finish(throwing: OpenCodeServeError.emptyResponse)
                    } else {
                        continuation.finish()
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (sid, stream)
    }
}

/// Only content contributes to the assistant's reply. A nil call closes its card.
package enum StreamEvent: Equatable {
    case content(String)
    case tool(id: String, call: NativeToolCall?)
    case outputLimit

    package var text: String {
        if case .content(let text) = self { return text }
        return ""
    }
}

/// One parsed `/event` line relevant to streaming.
package enum OpenCodeStreamEvent: Equatable {
    /// Text delta for an assistant message part in the given session.
    case delta(sessionID: String, messageID: String, text: String)
    case tool(sessionID: String, id: String, call: NativeToolCall?)
    case outputLimit(sessionID: String)
    /// The given session went idle (turn complete).
    case idle(sessionID: String)
}

/// Source of raw SSE lines from the serve `/event` endpoint.
/// Scripted in tests; live over URLSession in production.
package protocol OpenCodeEventSource {
    /// - Input: URL и заголовки.
    /// - Output: поток строк SSE.
    /// - What: контракт чтения event-stream.
    /// - Dependencies: нет.
    func lines(url: String, headers: [String: String]) -> AsyncThrowingStream<String, Error>
}

/// Live SSE reader: yields raw lines from a `text/event-stream` response.
package struct URLSessionEventSource: OpenCodeEventSource {

    package init() {}
    /// - Input: URL и заголовки.
    /// - Output: поток сырых строк.
    /// - What: открывает SSE-запрос через URLSession и отдаёт строки.
    /// - Dependencies: `URLSession`, `AsyncThrowingStream`.
    package func lines(url: String, headers: [String: String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let requestURL = URL(string: url) else {
                        throw OpenCodeServeError.transport("Bad event URL: \(url)")
                    }
                    var request = URLRequest(url: requestURL)
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    for (field, value) in headers {
                        request.setValue(value, forHTTPHeaderField: field)
                    }
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw OpenCodeServeError.http(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: "")
                    }
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
