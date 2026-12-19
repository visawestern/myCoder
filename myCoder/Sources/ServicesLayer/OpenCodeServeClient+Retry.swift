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
    /// - Dependencies: RequestRetryPolicy, streamSend, send, recoveredReply, ServeToolProgress.
    package static func retryingTurn(
        baseURL: String, headers: [String: String], modelID: String, text: String,
        providerID: String, sessionID: String?, messageID: String = OpenCodeRequestContext.requestID(),
        transport: DirectChatTransport = URLSessionDirectChatTransport(),
        events: OpenCodeEventSource = URLSessionEventSource(),
        retryNow: RetryNowSignal? = nil,
        sleep: @Sendable (TimeInterval) async throws -> Void = RequestRetryPolicy.defaultSleep,
        jitter: @Sendable () -> Double = RequestRetryPolicy.defaultJitter,
        onStatus: ((RetryNotice) async -> Void)? = nil,
        onProgress: ((String, [StreamingToolCard], [String]) async -> Void)? = nil,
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
                var snapshot = ""
                var tools = ServeToolProgress()
                do {
                    let (_, stream) = try await streamSend(
                        baseURL: baseURL, headers: headers, modelID: modelID, text: text, providerID: providerID,
                        sessionID: sid, messageID: messageID, transport: transport, events: events)
                    delivery = .accepted
                    for try await event in stream {
                        try Task.checkCancellation()
                        if case .content(let delta) = event {
                            snapshot += delta
                            await onUpdate(snapshot)
                        }
                        if let onProgress {
                            let lines = tools.update(event, text: snapshot)
                            await onProgress(snapshot, tools.progress.cards, lines)
                        }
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
                // The accepted stream ended and we must poll for its reply.
                // An interrupted call can no longer report live progress.
                if !tools.progress.cards.isEmpty && !tools.cut {
                    await onProgress?(snapshot, [], [])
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

/// Slots keep each parallel call's timer and byte thresholds stable across updates.
private struct ServeToolProgress {
    private var calls: [NativeToolCall] = []
    private(set) var progress = StreamingToolProgress()
    private(set) var cut = false

    /// - Input: событие принятого запроса и накопленный текст ответа.
    /// - Output: строки журнала при переходе порога размера или обрезке.
    /// - What: заменяет снимок по callID и сохраняет соседние вызовы при закрытии одного.
    /// - Dependencies: StreamEvent, StreamingToolProgress.
    mutating func update(_ event: StreamEvent, text: String) -> [String] {
        guard !cut else { return [] }
        switch event {
        case .content:
            break
        case .tool(let id, let call):
            if let index = calls.firstIndex(where: { $0.id == id }) {
                calls[index] = call ?? NativeToolCall()
            } else if let call {
                if let index = calls.firstIndex(where: { $0.id.isEmpty }) {
                    calls[index] = call
                } else {
                    calls.append(call)
                }
            }
        case .outputLimit:
            cut = true
        }
        return progress.update(text: text, calls: calls, cut: cut)
    }
}
