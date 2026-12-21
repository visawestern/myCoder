import Foundation

import MyCoderCore
import MyCoderServices

extension AppState {
    /// - Input: captured ids and whether the transport reports actual dispatch.
    /// - Output: identity for callbacks of this turn.
    /// - What: starts generation; app activity is derived from the phase owner.
    /// - Dependencies: `TurnPhaseCenter`.
    @MainActor
    @discardableResult
    package func beginGeneration(sessionID: String?, assistantID: String? = nil,
                                 awaitingDispatch: Bool = false,
                                 continuing previousTurn: TurnPhaseCenter.Turn? = nil) -> TurnPhaseCenter.Turn {
        let center = environment.turnPhases
        let turn = center.begin(sessionID: sessionID, assistantID: assistantID, continuing: previousTurn)
        // Direct may still be denied, or wait on quota before its first POST.
        if !awaitingDispatch { center.move(to: .requesting, for: turn) }
        if let sessionID { environment.console.store.setStatus(sessionID: sessionID, nil) }
        return turn
    }

    /// - Input: captured turn and terminal phase.
    /// - Output: whether this attempt still owned the transition.
    /// - What: ends only this turn; an old callback cannot clear a later attempt.
    /// - Dependencies: `TurnPhaseCenter`.
    @MainActor
    @discardableResult
    package func endGeneration(_ turn: TurnPhaseCenter.Turn, phase: TurnPhase = .finished) -> Bool {
        guard environment.turnPhases.move(to: phase, for: turn) else { return false }
        // The diagnostic log is durable; the transient countdown belongs
        // only to the lease that just ended.
        if let sessionID = turn.sessionID { environment.console.store.setStatus(sessionID: sessionID, nil) }
        return true
    }
}
