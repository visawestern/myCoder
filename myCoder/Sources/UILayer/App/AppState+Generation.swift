import Foundation

import MyCoderCore
import MyCoderServices

extension AppState {
    /// - Input: chat about to be modified by this window.
    /// - Output: false while a different window owns a turn there.
    /// - What: refuse before clearing a draft, rolling back an answer or taking a job.
    /// - Dependencies: AppEnvironment, localization.
    package func canModifyWorkspaceChat(_ id: String?) -> Bool {
        guard environment.isBusyInAnotherWindow(id) else { return true }
        // The selected composer already observes the live owner. Duplicating
        // this status in the header left it behind when the chat changed.
        if id != selectedSession?.id {
            publishShellActionNotice(L.t("This chat is running in another window"), tone: .warning)
        }
        return false
    }

    /// - Input: the chat resolved by the goal service, including unscoped commands.
    /// - Output: throws before a mutation if another window owns that chat.
    /// - What: checking a blank selection alone would miss the fallback goal.
    /// - Dependencies: canModifyWorkspaceChat, AppActionError.
    package func requireWritableGoalChat(_ id: String?) throws {
        guard canModifyWorkspaceChat(id) else {
            throw AppActionError.failed(L.t("This chat is running in another window"))
        }
    }

    /// - Input: the last window displaying this owner has closed.
    /// - Output: local approval waiters settle and the owning view cancels its running task.
    /// - What: a different window must neither inherit a prompt nor be blocked by it.
    /// - Dependencies: WindowGenerationStopNotification, ToolApprovalCenter, TurnPhaseCenter.
    package func workspaceWillClose() {
        let phases = environment.turnPhases
        let active = phases.activeSessionIDs
        if !active.isEmpty || isLoading || pendingQuestionRequest != nil || environment.workspaceActivity.hasReservations(for: phases) {
            WindowGenerationStopNotification.post(to: environment)
        }
        for item in environment.approvals.allPendingApprovals() {
            environment.approvals.resolve(id: item.approval.id, approved: false)
            notificationService.remove(item.approval.id)
        }
        pendingQuestionRequest = nil
        for id in active {
            if environment.headlessTurns.stop(id) { continue }
            if let turn = phases.turn(for: id), phases.isActive(turn) {
                endGeneration(turn, phase: .cancelled)
            }
        }
    }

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
        let center = environment.turnPhases
        guard center.move(to: phase, for: turn) else { return false }
        // A terminal observer can synchronously start the next attempt.
        // Its countdown must not be cleared by the attempt that just ended.
        if let sessionID = turn.sessionID, center.turn(for: sessionID, assistantID: turn.assistantID) == turn {
            environment.console.store.setStatus(sessionID: sessionID, nil)
        }
        return true
    }
}
