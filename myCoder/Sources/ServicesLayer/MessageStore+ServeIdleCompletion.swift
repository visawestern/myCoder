import MyCoderCore

/// A terminal Serve phase and, only when the row accepted it, its response classification.
package struct ServeIdleCompletionReceipt {
    package let phase: TurnPhase
    package let isEmptyResponse: Bool?

    /// - Input: exact originating turn and phase center.
    /// - Output: true until a synchronous observer replaces this terminal result.
    /// - What: prevents a retired panel action from clearing the successor of the idle event.
    /// - Dependencies: TurnPhaseCenter.
    @MainActor
    package func isCurrent(for turn: TurnPhaseCenter.Turn, in phases: TurnPhaseCenter) -> Bool {
        phases.turn(for: turn.sessionID) == turn && phases.phase(for: turn.sessionID) == phase
    }
}

extension MessageStore {
    /// - Input: owning Serve turn, its exact panel buffer if available, fallback text, and terminal publisher.
    /// - Output: a terminal receipt, with a response classification only for an accepted assistant row.
    /// - What: marks the owning row complete before changing phase and rejects a superseded result.
    /// - Dependencies: deliverTerminalAssistantReply, ProviderResponseValidationLogic.
    @MainActor
    package func deliverServeIdleCompletion(
        for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter, streamingText: String,
        completionText: String, finish: (TurnPhaseCenter.Turn, TurnPhase) -> Bool
    ) -> ServeIdleCompletionReceipt? {
        var emptyResponse: Bool?
        var terminal: TurnPhase?
        let delivered = deliverTerminalAssistantReply(for: turn, phases: phases, finish: { owner in
            let phase: TurnPhase
            if let emptyResponse {
                phase = emptyResponse ? .failed(reason: ProviderResponseValidationLogic.emptyCompletionMessage) : .finished
            } else {
                phase = .failed(reason: "Serve completion reply is unavailable.")
            }
            guard finish(owner, phase) else { return false }
            terminal = phase
            return true
        }) { message in
            let hasToolActivity = message.parts.contains { part in
                switch part {
                case .toolCall, .stepStart, .stepFinish: return true
                default: return false
                }
            }
            let completedText = ProviderResponseValidationLogic.serveCompletionText(
                message: message, streamingText: streamingText)
            let isEmpty = ProviderResponseValidationLogic.shouldReportEmptyCompletion(
                text: completedText, reasoning: message.reasoning, hasToolActivity: hasToolActivity)
            emptyResponse = isEmpty
            if isEmpty {
                message.content = ProviderResponseValidationLogic.emptyCompletionMessage
            } else if streamingText.isEmpty, message.content.isEmpty {
                message.content = completionText
            }
        }
        guard let terminal else { return nil }
        let receipt = ServeIdleCompletionReceipt(phase: terminal, isEmptyResponse: delivered ? emptyResponse : nil)
        return receipt.isCurrent(for: turn, in: phases) ? receipt : nil
    }
}
