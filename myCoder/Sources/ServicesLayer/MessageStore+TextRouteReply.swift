import MyCoderCore

extension MessageStore {
    /// - Input: text-only route outcome, originating attempt, its own stream buffer and terminal publisher.
    /// - Output: whether the row accepted the outcome and still owns terminal delivery.
    /// - What: preserves status-specific body, evidence and interruption state in the original chat
    ///   before publishing the terminal phase. The buffer must belong to the supplied turn.
    /// - Dependencies: deliverTerminalAssistantReply, ToolProtocolStripping, MessageResponseMergeLogic.
    @MainActor
    @discardableResult
    package func deliverRoutedTextReply(
        _ outcome: RoutedTurnOutcome, for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
        streamedText: String, stoppedPlaceholder: String, finish: (TurnPhaseCenter.Turn, TurnPhase) -> Bool
    ) -> Bool {
        let terminal: TurnPhase
        switch outcome.status {
        case .completed, .reviewLimitReached: terminal = .finished
        case .cancelled: terminal = .cancelled
        case .failed(let message): terminal = .failed(reason: message)
        }
        return deliverTerminalAssistantReply(for: turn, phases: phases, finish: { finish($0, terminal) }) { row in
            switch outcome.status {
            case .completed:
                row.content = ToolProtocolStripping.visibleText(from: outcome.finalText ?? "")
            case .reviewLimitReached:
                // Findings and the last draft, not a claim that review passed.
                row.content = outcome.finalText ?? ""
            case .cancelled:
                MessageResponseMergeLogic.finalizeStoppedResponse(
                    &row, streamingText: streamedText, finalText: outcome.finalText, placeholder: stoppedPlaceholder)
            case .failed(let message):
                row.content = message
            }
            row.usage = outcome.usage
            row.rawResponses = outcome.rawResponses
            row.parts.removeAll { if case .routeInfo = $0 { return true } else { return false } }
            if !outcome.chips.isEmpty { row.parts.append(.routeInfo(chips: outcome.chips)) }
        }
    }
}
