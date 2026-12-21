import MyCoderCore

extension MessageStore {
    /// - Input: captured tool-routed attempt, final assistant ID, phase owner, route output and finisher.
    /// - Output: whether the row accepted the result and still owns terminal delivery.
    /// - What: puts the route result on the originating row before publishing completion,
    ///   preserving the writer's existing text and any non-routing parts.
    /// - Dependencies: RoutedTurnLogic.chips, ToolProtocolStripping.visibleText, deliverTerminalAssistantReply.
    @MainActor
    @discardableResult
    package func deliverRoutedToolReply(
        for turn: TurnPhaseCenter.Turn, messageID: String, phases: TurnPhaseCenter,
        entries: [TurnRouteJournalEntry], text: String?, writerAnswered: Bool,
        finish: (TurnPhaseCenter.Turn) -> Bool
    ) -> Bool {
        guard turn.assistantID == messageID else { return false }
        let chips = RoutedTurnLogic.chips(entries: entries)
        let content = writerAnswered ? nil : text.map { ToolProtocolStripping.visibleText(from: $0) }
        return deliverTerminalAssistantReply(for: turn, phases: phases, finish: finish) { row in
            if let content { row.content = content }
            row.parts.removeAll { if case .routeInfo = $0 { return true } else { return false } }
            if !chips.isEmpty { row.parts.append(.routeInfo(chips: chips)) }
        }
    }
}
