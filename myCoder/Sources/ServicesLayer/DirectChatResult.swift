import MyCoderCore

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
    /// Any native fragment was observed, including one with no complete name.
    /// This is local transport evidence only; it does not add a runnable call.
    let nativeToolProgressObserved: Bool
    /// Evidence for provider health, independent of retaining a partial answer.
    let reportedProviderError: ProviderError?

    package init(content: String, reasoning: String? = nil, usage: UsageCapture? = nil,
         rawEvents: [String] = [], finishReason: String? = nil,
         toolCalls: [NativeToolCall] = [], continuationsUsed: Int = 0) {
        self.init(content: content, reasoning: reasoning, usage: usage, rawEvents: rawEvents,
                  finishReason: finishReason, toolCalls: toolCalls, continuationsUsed: continuationsUsed,
                  wireEvidence: .unverified)
    }

    init(content: String, reasoning: String? = nil, usage: UsageCapture? = nil,
         rawEvents: [String] = [], finishReason: String? = nil,
         toolCalls: [NativeToolCall] = [], continuationsUsed: Int = 0, wireEvidence: WireEvidence,
         reportedProviderError: ProviderError? = nil, nativeToolProgressObserved: Bool = false) {
        self.content = content
        self.reasoning = reasoning
        self.usage = usage
        self.rawEvents = rawEvents
        self.finishReason = finishReason
        self.toolCalls = toolCalls
        self.continuationsUsed = continuationsUsed
        self.wireEvidence = wireEvidence
        self.nativeToolProgressObserved = nativeToolProgressObserved || !toolCalls.isEmpty
        self.reportedProviderError = reportedProviderError
    }

    // Keep existing response equality independent of presentation and health evidence.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.content == rhs.content && lhs.reasoning == rhs.reasoning && lhs.usage == rhs.usage
            && lhs.rawEvents == rhs.rawEvents && lhs.finishReason == rhs.finishReason
            && lhs.toolCalls == rhs.toolCalls && lhs.continuationsUsed == rhs.continuationsUsed
    }
}
