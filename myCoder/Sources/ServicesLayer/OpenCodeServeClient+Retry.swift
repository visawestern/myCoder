import Foundation
import MyCoderCore

extension OpenCodeServeClient {
    private enum Delivery {
        case ready, uncertain, accepted
    }

    /// - Input: параметры локального serve, транспорт, часы и подписчики UI.
    /// - Output: полная реплика и идентификатор сессии.
    /// - What: сохраняет один messageID на весь ход. После принятия запроса
    ///   сервером восстанавливает ответ чтением, не повторяя отправку.
    /// - Dependencies: RequestRetryPolicy, streamSend, send, recoveredReply.
    package static func retryingTurn(
        baseURL: String, headers: [String: String], modelID: String, text: String,
        providerID: String, sessionID: String?, messageID: String = OpenCodeRequestContext.requestID(),
        transport: DirectChatTransport = URLSessionDirectChatTransport(),
        events: OpenCodeEventSource = URLSessionEventSource(),
        retryNow: RetryNowSignal? = nil,
        sleep: @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep,
        jitter: @Sendable () -> Double = RequestRetryPolicy.defaultJitter,
        onStatus: ((RetryNotice) async -> Void)? = nil,
        onUpdate: (String) async -> Void = { _ in }
    ) async throws -> SendResult {
        var jsonHeaders = headers
        jsonHeaders["Content-Type"] = "application/json"
        var currentSession = sessionID
        var delivery = Delivery.ready
        var blocking = false
        return try await RequestRetryPolicy.withRetries(
            retryNow: retryNow, sleep: sleep, jitter: jitter, onStatus: onStatus
        ) {
            let sid = try await resolveSession(baseURL: baseURL, headers: jsonHeaders,
                                               sessionID: currentSession, text: text, transport: transport)
            currentSession = sid
            if delivery == .ready {
                do {
                    let (_, stream) = try await streamSend(
                        baseURL: baseURL, headers: headers, modelID: modelID, text: text, providerID: providerID,
                        sessionID: sid, messageID: messageID, transport: transport, events: events)
                    delivery = .accepted
                    var snapshot = ""
                    for try await event in stream {
                        try Task.checkCancellation()
                        snapshot += event.text
                        await onUpdate(snapshot)
                    }
                    try Task.checkCancellation()
                    if ProviderResponseValidationLogic.hasVisibleContent(snapshot) {
                        return SendResult(content: snapshot, sessionID: sid)
                    }
                } catch {
                    if error is CancellationError || Task.isCancelled { throw CancellationError() }
                    if delivery != .accepted {
                        switch error {
                        case OpenCodeServeError.http(let status, _) where [404, 405, 501].contains(status):
                            blocking = true
                        case OpenCodeServeError.transport:
                            delivery = .uncertain
                        default:
                            throw error
                        }
                    }
                }
                if blocking && delivery == .ready {
                    do {
                        return try await send(baseURL: baseURL, headers: headers, modelID: modelID, text: text,
                                              providerID: providerID, sessionID: sid, messageID: messageID,
                                              transport: transport)
                    } catch OpenCodeServeError.transport {
                        delivery = .uncertain
                    } catch OpenCodeServeError.emptyResponse {
                        delivery = .accepted
                    }
                }
            }
            try Task.checkCancellation()
            return try await recoveredReply(baseURL: baseURL, headers: headers, sessionID: sid, messageID: messageID,
                                            delivery: &delivery, transport: transport)
        }
    }

    /// - Input: сессия, ID отправленного сообщения и состояние доставки.
    /// - Output: завершённый ответ именно на этот запрос либо ошибка для повтора.
    /// - What: старый ответ, незавершённый текст и промежуточный вызов инструмента
    ///   не завершают ход. Потеря HTTP-ответа требует сверки с историей сервера.
    /// - Dependencies: messageListURL, DirectChatTransport.
    private static func recoveredReply(
        baseURL: String, headers: [String: String], sessionID: String, messageID: String,
        delivery: inout Delivery, transport: DirectChatTransport
    ) async throws -> SendResult {
        guard let (status, data) = await transport.get(url: messageListURL(baseURL: baseURL, sessionID: sessionID),
                                                       headers: headers) else {
            throw OpenCodeServeError.transport("No response from \(baseURL)")
        }
        try Task.checkCancellation()
        guard (200..<300).contains(status) else {
            throw OpenCodeServeError.http(status: status, body: String(decoding: data, as: UTF8.self))
        }
        guard let entries = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw OpenCodeServeError.decode
        }
        for entry in entries.reversed() {
            guard let info = entry["info"] as? [String: Any] else { continue }
            if info["id"] as? String == messageID { delivery = .accepted }
            guard info["role"] as? String == "assistant", info["parentID"] as? String == messageID else { continue }
            delivery = .accepted
            if info["error"] is [String: Any] {
                delivery = .ready
                throw OpenCodeServeError.emptyResponse
            }
            let time = info["time"] as? [String: Any]
            let finish = info["finish"] as? String
            guard finish != "tool-calls", finish != "unknown",
                  finish == "stop" || time?["completed"] is NSNumber,
                  let text = extractText(from: try JSONSerialization.data(withJSONObject: entry)),
                  ProviderResponseValidationLogic.hasVisibleContent(text) else {
                throw OpenCodeServeError.emptyResponse
            }
            return SendResult(content: text, sessionID: sessionID)
        }
        if delivery == .uncertain { delivery = .ready }
        throw OpenCodeServeError.emptyResponse
    }
}
