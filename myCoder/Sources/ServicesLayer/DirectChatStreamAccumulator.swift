import Foundation

import MyCoderCore

/// Accumulates an OpenAI-compatible SSE stream (`stream: true`) into readable
/// text. Kept separate from the network call so the delta/`[DONE]`/usage
/// parsing can be tested without a server.
package struct DirectChatStreamAccumulator: Sendable {

    package init() {}
    package private(set) var content = ""
    package private(set) var reasoning = ""
    package private(set) var usage: UsageCapture?
    package private(set) var sawDataLine = false
    /// Concatenated non-SSE lines. Some providers ignore `stream: true` and
    /// answer with one plain JSON body; that body is parsed on completion
    /// instead of being mistaken for streaming deltas.
    package private(set) var rawText = ""
    /// Raw `data:` payloads in arrival order (debug "Сырой ответ" button).
    package private(set) var rawEvents: [String] = []
    /// Последний непустой `finish_reason` провайдера (`length` = обрыв
    /// лимитом вывода). Более поздний чанк с `null` его не стирает.
    package private(set) var finishReason: String?
    /// Провайдер прислал маркер конца `[DONE]`. Без него и без
    /// `finish_reason` закрытый сокет — прерванный стрим (п. 1.3).
    package private(set) var sawDone = false
    /// Error message a provider sent INSIDE the SSE stream
    /// (`data: {"error":{"message":…}}`) instead of an HTTP status.
    package private(set) var streamError: String?
    /// Нативные вызовы инструментов, склеенные по index (книга, п. 2.1).
    package private(set) var nativeToolCalls = NativeToolCallAccumulator()

    /// The visible reasoning text: real plain thinking only. Providers that
    /// send non-text reasoning records (e.g. mercury-3's
    /// `reasoning.encrypted` details) contribute nothing readable, so nothing
    /// is shown (user directive 2026-10-31: normal reasoning or none).
    package var visibleReasoning: String {
        reasoning
    }

    /// Feed one line of the HTTP body. Returns the new visible state only when
    /// this line actually changed the answer.
    /// - Input: строка SSE и размер контекста для оценки usage.
    /// - Output: обновление видимого текста или nil.
    /// - What: разбирает delta/message/usage, копит текст и rawEvents.
    /// - Dependencies: `apply`, `applyFullMessage`, `DirectChatClient`.
    package mutating func ingest(_ line: String, contextBytes: Int = 0) -> DirectChatStreamUpdate? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else { return nil }
        guard trimmed.hasPrefix("data:") else {
            rawText += line + "\n"
            return nil
        }

        sawDataLine = true
        let payload = String(trimmed.dropFirst("data:".count))
            .trimmingCharacters(in: .whitespaces)
        if !payload.isEmpty {
            rawEvents.append(payload)
        }
        if payload == "[DONE]" {
            sawDone = true
            return snapshot(changed: true)
        }
        guard !payload.isEmpty, // пустой data-кадр — не ошибка разбора
              let data = payload.data(using: .utf8),
              let json = AppLog.attempt("Parse stream event: \(payload.prefix(300))", {
                  try JSONSerialization.jsonObject(with: data)
              }) as? [String: Any] else {
            return nil
        }

        var changed = false
        if let message = Self.errorMessage(in: json) {
            streamError = message
        }
        if let choice = (json["choices"] as? [[String: Any]])?.first {
            if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
                finishReason = reason
            }
            if let delta = choice["delta"] as? [String: Any] {
                if apply(delta) { changed = true }
                if let rawCalls = delta["tool_calls"] as? [[String: Any]],
                   nativeToolCalls.ingest(rawCalls) { changed = true }
            }
            // A provider may resend the whole message instead of a delta.
            if let message = choice["message"] as? [String: Any] {
                if applyFullMessage(message) { changed = true }
                if let rawCalls = message["tool_calls"] as? [[String: Any]],
                   ingestFullToolCalls(rawCalls) { changed = true }
            }
        }
        // Ollama-native shape, in case the endpoint proxies /api/chat.
        if let message = json["message"] as? [String: Any],
           applyFullMessage(message) {
            changed = true
        }
        if let parsedUsage = DirectChatClient.usage(from: json, contextBytes: contextBytes) {
            usage = parsedUsage
            changed = true
        }
        return changed ? snapshot(changed: true) : nil
    }

    package var isEmpty: Bool {
        content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && visibleReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && nativeToolCalls.calls.isEmpty
    }

    /// - Input: нет.
    /// - Output: итог этого сетевого ответа.
    /// - What: собирает текст, reasoning, usage, сырые события, finish_reason
    ///   и нативные вызовы инструментов.
    /// - Dependencies: `NativeToolCallAccumulator`.
    package func result() -> DirectChatResult {
        DirectChatResult(
            content: content,
            reasoning: visibleReasoning.isEmpty ? nil : visibleReasoning,
            usage: usage,
            rawEvents: rawEvents,
            finishReason: finishReason,
            toolCalls: nativeToolCalls.completeCalls()
        )
    }

    /// - Input: `message.tool_calls` из не-SSE чанка (позиция = index).
    /// - Output: true, если что-то принято.
    /// - What: приводит полную форму к потоковой и склеивает тем же кодом.
    /// - Dependencies: `NativeToolCallAccumulator.ingest`.
    private mutating func ingestFullToolCalls(_ rawCalls: [[String: Any]]) -> Bool {
        let indexed = rawCalls.enumerated().map { index, raw -> [String: Any] in
            var copy = raw
            copy["index"] = index
            return copy
        }
        return nativeToolCalls.ingest(indexed)
    }

    /// - Input: one decoded SSE payload.
    /// - Output: the provider's error text, or nil when the chunk is not an error.
    /// - What: reads `error.message`, a plain `error` string or `detail`.
    /// - Dependencies: none.
    package static func errorMessage(in json: [String: Any]) -> String? {
        if let error = json["error"] as? [String: Any] {
            return (error["message"] as? String) ?? (error["code"] as? String) ?? "provider error"
        }
        if let error = json["error"] as? String, !error.isEmpty { return error }
        return nil
    }

    /// Result of a response body that was not SSE at all.
    /// - Input: размер контекста для оценки usage.
    /// - Output: разобранный ответ или nil, если тело не JSON.
    /// - What: провайдер проигнорировал stream:true и прислал один JSON.
    /// - Dependencies: `DirectChatClient.parseResponse`.
    package func fallbackResult(contextBytes: Int) -> DirectChatResult? {
        guard !rawText.isEmpty else { return nil }
        let data = Data(rawText.utf8)
        return DirectChatClient.parseResponse(data, contextBytes: contextBytes)
    }

    // MARK: - Private

    /// - Input: канал delta с content/reasoning.
    /// - Output: true, если видимый текст изменился.
    /// - What: дописывает дельты к накопленному ответу.
    /// - Dependencies: `textValue`, `DirectChatClient.reasoningText`.
    private mutating func apply(_ channel: [String: Any]) -> Bool {
        var changed = false
        if let text = Self.textValue(channel["content"]) {
            content += text
            changed = true
        }
        if let thinking = DirectChatClient.reasoningText(in: channel) {
            reasoning += thinking
            changed = true
        }
        return changed
    }

    /// Full-message chunks replace (not append) the visible text: the provider
    /// is resending cumulative content.
    /// - Input: полное message с content/reasoning.
    /// - Output: true, если текст изменился.
    /// - What: заменяет накопленное на присланное целиком.
    /// - Dependencies: `textValue`, `DirectChatClient.reasoningText`.
    private mutating func applyFullMessage(_ message: [String: Any]) -> Bool {
        var changed = false
        if let text = Self.textValue(message["content"]), text != content {
            content = text
            changed = true
        }
        if let thinking = DirectChatClient.reasoningText(in: message), thinking != reasoning {
            reasoning = thinking
            changed = true
        }
        return changed
    }

    /// `content` may be a plain string or an array of `{type: "text", text: …}`
    /// blocks (some gateways stream the multimodal form).
    /// - Input: сырое значение content.
    /// - Output: склеенный текст или nil.
    /// - What: понимает строку и массив текстовых блоков.
    /// - Dependencies: нет.
    package static func textValue(_ raw: Any?) -> String? {
        if let text = raw as? String { return text }
        if let blocks = raw as? [[String: Any]] {
            let joined = blocks.compactMap { block -> String? in
                if let text = block["text"] as? String { return text }
                if let text = block["content"] as? String { return text }
                return nil
            }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    /// - Input: изменилось ли что-то на этой строке.
    /// - Output: обновление видимого текста или nil.
    /// - What: отдаёт текущий срез, только если был прогресс.
    /// - Dependencies: нет.
    private func snapshot(changed: Bool) -> DirectChatStreamUpdate? {
        guard changed else { return nil }
        return DirectChatStreamUpdate(content: content, reasoning: visibleReasoning, usage: usage,
                                      nativeCalls: nativeToolCalls.calls)
    }
}
