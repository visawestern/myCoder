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

    /// - Input: one turn's timer, its captured session, and commit outcome.
    /// - Output: none; appends the timing receipt once.
    /// - What: Stop may invalidate the phase reducer before teardown; logging
    ///   still goes only to the original session and never updates its phase.
    /// - Dependencies: TurnTimeline.summary, ChatConsole.record.
    package func recordDirectTiming(_ timeline: TurnTimeline, sessionID: String?, completed: Bool) async {
        if let line = timeline.summary(completed: completed) {
            await appState.environment.console.record(sessionID, line)
        }
    }
}
