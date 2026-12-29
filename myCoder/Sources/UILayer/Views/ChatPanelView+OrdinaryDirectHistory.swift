import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension DirectSendPreparationResult {
    /// - Input: captured normal mode and the actual current host notice, if any.
    /// - Output: exact ordinary admission request only for the direct caller.
    /// - What: keep the current user separate from history and never guess a retry row.
    /// - Dependencies: captured route, appendedUserMessageID, ordinaryHistoryDirectory.
    func directHistoryAdmission(rawText: String, warning: Message?) -> DirectOpenAIHistoryAdmission {
        .composer(mode: collectionMode, input: .init(userID: appendedUserMessageID,
            directory: ordinaryHistoryDirectory, rawAuthoredText: rawText,
            knownNotices: warning.map { [.init(rowID: $0.id, content: $0.content)] } ?? []))
    }
}


extension ChatPanelView {
    /// - Input: Exact chat to which the successor would belong.
    /// - Output: Coherent stored scope, or nil for an unsaved new chat.
    /// - What: Check local and sibling writers plus durable unknown state before consuming work.
    /// - Dependencies: OrdinarySuccessorAdmission, selected session registry.
    @MainActor func captureSettledOrdinaryPredecessor(sessionID: String?) throws -> OrdinaryStoredHistoryScope? {
        let directory = sessionID.flatMap { id in
            appState.sessions.first { $0.id.utf8.elementsEqual(id.utf8) }?.directory
        }
        return try OrdinarySuccessorAdmission.capture(sessionID: sessionID, directory: directory,
            bridge: appState.databaseBridge, store: messageStore, phases: appState.environment.turnPhases,
            activity: appState.environment.workspaceActivity)
    }

    /// - Input: Exact captured old-history scope and intended chat.
    /// - Output: True only if the same saved owner still has no unresolved ordinary attempt.
    /// - What: Never recapture a different chat or storage generation after an await.
    /// - Dependencies: OrdinarySuccessorAdmission.recheck.
    @MainActor func isSettledOrdinaryPredecessorCurrent(_ scope: OrdinaryStoredHistoryScope?, sessionID: String?) -> Bool {
        do {
            try OrdinarySuccessorAdmission.recheck(scope, sessionID: sessionID, bridge: appState.databaseBridge,
                store: messageStore, phases: appState.environment.turnPhases, activity: appState.environment.workspaceActivity)
            return true
        } catch { return false }
    }

    /// - Input: A held admission error from the actual predecessor guard.
    /// - Output: Localized status; does not consume the draft or queue.
    /// - What: Distinguish a still-settling live action from unknown persisted outcome.
    /// - Dependencies: OrdinaryHistoryFailureCopy.
    @MainActor func reportHeldOrdinaryPredecessor(_ error: Error) {
        appState.shellActionNotice = OrdinaryHistoryFailureCopy.priorAttemptHeld(appState.appLanguage,
            settling: (error as? OrdinarySuccessorAdmission.Hold) == .settling)
        appState.shellActionNoticeTone = .warning
    }

    /// - Input: Exact target chat; report=false for passive queue admission.
    /// - Output: True after shared live and durable predecessor checks.
    /// - What: Retain held input without an optimistic duplicate or provider request.
    /// - Dependencies: captureSettledOrdinaryPredecessor.
    @MainActor func admitSettledOrdinaryPredecessor(sessionID: String?, report: Bool = true) -> Bool {
        do {
            _ = try captureSettledOrdinaryPredecessor(sessionID: sessionID)
            return true
        }
        catch {
            if report { reportHeldOrdinaryPredecessor(error) }
            return false
        }
    }

    /// - Input: Captured predecessor and exact new attempt before provider dispatch.
    /// - Output: Terminal local failure without a model request.
    /// - What: Report a now-unknown predecessor rather than fabricate a model response.
    /// - Dependencies: MessageStore.deliverTerminalAssistantReply, AppState.endGeneration.
    @MainActor func failUnsettledOrdinaryDispatch(_ turn: TurnPhaseCenter.Turn) {
        let reason = OrdinaryHistoryFailureCopy.priorAttemptHeld(appState.appLanguage, settling: false)
        let phases = appState.environment.turnPhases
        _ = messageStore.deliverTerminalAssistantReply(for: turn, phases: phases,
            finish: { appState.endGeneration($0, phase: .failed(reason: reason)) }, fill: { $0.content = reason })
        if currentAssistantTurn == turn, phases.turn(for: turn.sessionID) == turn, !phases.isActive(turn) {
            currentAssistantTurn = nil
            currentAssistantMessageID = nil
            streamingText = ""
            appState.isLoading = false
        }
    }
}
