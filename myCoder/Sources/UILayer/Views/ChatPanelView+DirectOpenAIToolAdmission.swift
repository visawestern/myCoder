import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension DirectSendPreparationResult {
    /// - Input: real binding witnesses from the same MCP discovery used to compose this turn.
    /// - Output: an explicitly captured catalog only for the actual direct, single-route branch.
    /// - What: distinguish a verified empty discovery from legacy/role/preview (nil).
    /// - Dependencies: CapturedDirectRoute, ModelRoutingMode.
    func capturedMCPBindingsForDirectTurn(_ bindings: [CapturedTurnToolAdmission.MCPBinding])
        -> [CapturedTurnToolAdmission.MCPBinding]? {
        guard capturedRoutingMode == .single, capturedRoute.primary != nil else { return nil }
        return bindings
    }
}

extension ChatPanelView {
    /// - Input: original direct attempt, root, saved predecessor and installed ordinary binding.
    /// - Output: true while that exact stored owner and phase still admit tool decisions.
    /// - What: denial-only, independent of a later visible chat or current model selection;
    ///   retain the existing continuation-specific gate where applicable.
    /// - Dependencies: OrdinaryDirectHistorySendService, OrdinarySuccessorAdmission.
    @MainActor func capturedDirectToolScopeIsCurrent(
        turn: TurnPhaseCenter.Turn, capturedToolRoot: String?, isProjectless: Bool,
        predecessor: OrdinaryStoredHistoryScope?, preparedOrdinary: PreparedOrdinaryDirectHistory?,
        handoff: ProjectContinuationHandoff?, knownNotice: Message?
    ) -> Bool {
        let phases = appState.environment.turnPhases
        guard !Task.isCancelled, phases.isActive(turn), !phases.isOrdinaryTerminalReserved(turn),
              let predecessor, let capturedToolRoot, capturedToolRoot.hasPrefix("/"),
              !capturedToolRoot.utf8.contains(0),
              turn.sessionID?.utf8.elementsEqual(predecessor.owner.sessionID.utf8) == true
        else { return false }
        let owner = predecessor.owner
        if isProjectless {
            guard owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8),
                  ProjectlessWorkspaceLogic.isProjectless(sessionDirectory: owner.storedDirectory)
            else { return false }
        } else {
            guard owner.storedDirectory.utf8.elementsEqual(capturedToolRoot.utf8) else { return false }
        }
        guard isProjectContinuationDispatchCurrent(handoff, turn: turn, knownNotice: knownNotice)
        else { return false }
        if let preparedOrdinary {
            guard preparedOrdinary.binding.turn == turn, preparedOrdinary.binding.owner == owner,
                  preparedOrdinary.binding.storage == predecessor.storage,
                  preparedOrdinary.binding.bridge === appState.databaseBridge else { return false }
            do {
                try preparedOrdinary.admitDispatch(store: messageStore, phases: phases)
                return true
            } catch { return false }
        }
        return isSettledOrdinaryPredecessorCurrent(predecessor, sessionID: turn.sessionID)
    }
}
