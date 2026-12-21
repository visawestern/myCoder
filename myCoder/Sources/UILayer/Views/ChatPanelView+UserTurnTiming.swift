import MyCoderServices

extension ChatPanelView {
    /// - Input: end-to-end timeline and exact user turn lease.
    /// - Output: none.
    /// - What: reports completion, failure or Stop once in the originating chat.
    /// - Dependencies: TurnPhaseCenter, TurnTimeline, ChatConsole.
    @MainActor
    func observeUserTurnTiming(_ timeline: TurnTimeline, for turn: TurnPhaseCenter.Turn) {
        let console = appState.environment.console
        let session = turn.sessionID
        appState.environment.turnPhases.observeTerminal(for: turn) { phase in
            if phase != .finished { timeline.markInterruption() }
            guard let line = timeline.summary(completed: phase == .finished) else { return }
            Task { await console.record(session, line) }
        }
    }
}
