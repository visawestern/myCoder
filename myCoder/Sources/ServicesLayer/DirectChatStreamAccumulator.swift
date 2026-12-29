import Foundation

import MyCoderCore

/// Accumulates an OpenAI-compatible SSE stream (`stream: true`) into readable
/// text. Kept separate from the network call so the delta/`[DONE]`/usage
/// parsing can be tested without a server.
package struct DirectChatStreamAccumulator: Sendable {

    package init(recordUsageEvents: Bool = false) {
        self.recordUsageEvents = recordUsageEvents
    }

    private let recordUsageEvents: Bool
    package private(set) var content = ""
    package private(set) var reasoning = ""
    package private(set) var usage: UsageCapture?
    private var usageWire: ProviderUsage?
    // Last exact report of this physical attempt; never aggregate with quota values.
    private(set) var ordinaryDiagnosticUsage = OrdinaryAttemptDiagnostics.Usage(promptTokens: nil, completionTokens: nil)
    private var usageModel: String?
    package private(set) var sawDataLine = false
    /// Concatenated non-SSE lines. Some providers ignore `stream: true` and
    /// answer with one plain JSON body; that body is parsed on completion
    /// instead of being mistaken for streaming deltas.
    package private(set) var rawText = ""
    /// Raw `data:` payloads in arrival order (debug "Сырой ответ" button).
    package private(set) var rawEvents: [String] = []
    /// An early usage report must remain available after a long answer
    /// without rescanning every token on exit.
    private(set) var usageEventIndexes: [Int] = []
    /// Последний непустой `finish_reason` провайдера (`length` = обрыв
    /// лимитом вывода). Более поздний чанк с `null` его не стирает.
    package private(set) var finishReason: String?
    /// Провайдер прислал маркер конца `[DONE]`. Без него и без
    /// `finish_reason` закрытый сокет — прерванный стрим (п. 1.3).
    package private(set) var sawDone = false
    /// Error message a provider sent INSIDE the SSE stream
    /// (`data: {"error":{"message":…}}`) instead of an HTTP status.
    package var streamError: String? { reportedProviderError?.message }
    private var reportedProviderError: ProviderError?
    private var sawUndecodablePayload = false
    /// Presentation proof only; later answer bytes need their own terminal, while usage can follow it.
    private var terminalFollowsAnswer = false
    /// Нативные вызовы инструментов, склеенные по index (книга, п. 2.1).
    package private(set) var nativeToolCalls = NativeToolCallAccumulator()
    // Rejected fragments are still evidence of an attempted native tool response.
    private var nativeToolProgressObserved = false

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
            terminalFollowsAnswer = true
            return snapshot(changed: true)
        }
        guard !payload.isEmpty else { return nil } // пустой data-кадр — не ошибка разбора
        let data = Data(payload.utf8)
        let chunk: ChatCompletionChunk
        do {
            chunk = try ChatCompletionChunk.decode(data)
        } catch {
            sawUndecodablePayload = true
            // Neither frame previews nor decoder details belong in the ordinary log.
            AppLog.reportFailure("Parse stream event (\(data.count) bytes)", error: DirectChatError.decode)
            return nil
        }

        nativeToolProgressObserved = nativeToolProgressObserved
            || DirectStreamRecoveryPolicy.observedNativeToolProgress(in: chunk)
        var changed = false
        var terminalInThisFrame = false
        if let error = chunk.error {
            reportedProviderError = error
        } else if let report = chunk.usage {
            ordinaryDiagnosticUsage = report.ordinaryAttemptUsage
        }
        if let choice = chunk.choices.first {
            if let reason = choice.finishReason, !reason.isEmpty {
                finishReason = reason
                terminalInThisFrame = true
            }
            if let delta = choice.delta {
                if apply(delta) { changed = true }
                if nativeToolCalls.ingest(delta.toolCalls) { changed = true }
            }
            // A provider may resend the whole message instead of a delta.
            if let message = choice.message {
                if applyFullMessage(message) { changed = true }
                if replaceFullToolCalls(message.toolCalls) { changed = true }
            }
        }
        // Ollama-native shape, in case the endpoint proxies /api/chat.
        if let message = chunk.message, applyFullMessage(message) {
            changed = true
        }
        // A frame can contain both its final text and the stop reason.
        if terminalInThisFrame { terminalFollowsAnswer = true }
        if recordUsageEvents && chunk.usage?.recordedCacheUsage.hasReportedValue == true {
            if usageEventIndexes.count == RecordedAPIAttempt.reportLimit { usageEventIndexes.removeFirst() }
            usageEventIndexes.append(rawEvents.count - 1)
        }
        if applyUsage(from: chunk, contextBytes: contextBytes) { changed = true }
        return changed ? snapshot(changed: true) : nil
    }

    /// - Input: a decoded frame and context size of this physical SSE attempt.
    /// - Output: true if its cumulative, provider-reported capture changed.
    /// - What: keep missing fields within one response; never carry values to another identity.
    /// - Dependencies: ProviderUsage.retainingOmitted, DirectChatClient.usage.
    private mutating func applyUsage(from chunk: ChatCompletionChunk, contextBytes: Int) -> Bool {
        let changedIdentity = Self.changedLabel(usageModel, chunk.model)
            || Self.changedLabel(usageWire?.providerID, chunk.usage?.providerID)
        if changedIdentity {
            usageWire = nil
            usageModel = nil
        }
        if let model = chunk.model, !model.isEmpty { usageModel = model }
        if let report = chunk.usage { usageWire = report.retainingOmitted(from: usageWire) }

        guard changedIdentity || chunk.usage != nil else { return false }
        var merged = chunk
        merged.usage = usageWire
        merged.model = usageModel
        let updated = DirectChatClient.usage(from: merged, contextBytes: contextBytes)
        guard usage != updated else { return false }
        usage = updated
        return true
    }

    /// - Input: previous and incoming source labels.
    /// - Output: true only for two known, distinct identities.
    /// - What: missing or empty metadata is not a provider or model change.
    /// - Dependencies: none.
    private static func changedLabel(_ previous: String?, _ incoming: String?) -> Bool {
        guard let previous, let incoming, !previous.isEmpty, !incoming.isEmpty else { return false }
        return previous != incoming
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
            toolCalls: nativeToolCalls.completeCalls(),
            wireEvidence: terminalFollowsAnswer && streamError == nil && !sawUndecodablePayload
                ? .cleanTerminal : .unverified,
            reportedProviderError: reportedProviderError,
            nativeToolProgressObserved: nativeToolProgressObserved
        )
    }

    /// - Input: `message.tool_calls` из полного SSE-снимка (позиция = index).
    /// - Output: true, если снимок изменил принятые вызовы.
    /// - What: заменяет предшествующие фрагменты целиком, чтобы JSON аргументов
    ///   не дописывался дважды; пустой снимок без имени не стирает фрагменты.
    /// - Dependencies: `NativeToolCallAccumulator.ingest`.
    private mutating func replaceFullToolCalls(_ calls: [ToolCallDelta]) -> Bool {
        guard !calls.isEmpty else { return false }
        let indexed = calls.enumerated().map { position, call -> ToolCallDelta in
            var copy = call
            copy.index = position
            return copy
        }
        var replacement = NativeToolCallAccumulator()
        replacement.ingest(indexed)
        guard replacement.calls.contains(where: \.isComplete), replacement != nativeToolCalls else { return false }
        nativeToolCalls = replacement
        return true
    }

    /// - Input: one decoded SSE payload.
    /// - Output: the provider's error text, or nil when the chunk is not an error.
    /// - What: reads `error.message`, `error.code` or a plain `error` string.
    /// - Dependencies: `ChatCompletionChunk`.
    package static func errorMessage(in chunk: ChatCompletionChunk) -> String? {
        chunk.error?.message
    }

    /// Result of a response body that was not SSE at all.
    /// - Input: размер контекста для оценки usage.
    /// - Output: разобранный ответ или nil, если тело не JSON.
    /// - What: провайдер проигнорировал stream:true и прислал один JSON.
    /// - Dependencies: `DirectChatClient.parseResponse`.
    package func fallbackResult(contextBytes: Int) -> DirectChatResult? {
        guard !rawText.isEmpty else { return nil }
        let data = Data(rawText.utf8)
        return DirectChatClient.parseResponse(data, contextBytes: contextBytes, retainEmptyNativeEvidence: true)
    }

    // MARK: - Private

    /// - Input: дельта с content/reasoning.
    /// - Output: true, если видимый текст изменился.
    /// - What: дописывает дельты к накопленному ответу.
    /// - Dependencies: `ChatCompletionMessage`.
    private mutating func apply(_ delta: ChatCompletionMessage) -> Bool {
        var changed = false
        if let text = delta.text {
            if terminalFollowsAnswer, ProviderResponseValidationLogic.hasVisibleContent(text) {
                terminalFollowsAnswer = false
            }
            content += text
            changed = true
        }
        if let thinking = delta.reasoning {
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
    /// - Dependencies: `ChatCompletionMessage`.
    private mutating func applyFullMessage(_ message: ChatCompletionMessage) -> Bool {
        var changed = false
        if let text = message.text, text != content {
            terminalFollowsAnswer = false
            content = text
            changed = true
        }
        if let thinking = message.reasoning, thinking != reasoning {
            reasoning = thinking
            changed = true
        }
        return changed
    }

    /// `content` may be a plain string or an array of `{type: "text", text: …}`
    /// blocks (some gateways stream the multimodal form).
    /// - Input: значение content.
    /// - Output: склеенный текст или nil.
    /// - What: понимает строку и массив текстовых блоков.
    /// - Dependencies: `ProviderText.value`.
    package static func textValue(_ raw: JSONValue?) -> String? {
        ProviderText.value(raw)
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
