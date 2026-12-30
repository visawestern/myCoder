import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension DirectSendPreparationResult {
    /// - Input: real binding witnesses from the same MCP discovery used to compose this turn.
    /// - Output: an explicitly captured catalog for the direct branch or registered-project routed writer.
    /// - What: distinguish a verified empty discovery from legacy/preview; a routed reader
    ///   retains its independent read-only allowlist, and unscoped routed writers stay legacy.
    /// - Dependencies: CapturedDirectRoute, ModelRoutingMode.
    func capturedMCPBindingsForDirectTurn(_ bindings: [CapturedTurnToolAdmission.MCPBinding])
        -> [CapturedTurnToolAdmission.MCPBinding]? {
        guard capturedRoute.primary != nil else { return nil }
        if capturedRoutingMode == .single { return bindings }
        // The writer reuses this actual instruction; it does not perform another
        // name lookup. Only the exact registered project with saved scope can
        // supply the immutable tool root for the later routed host.
        guard capturedRoutingMode == .perRole, let scope = ordinaryPredecessorScope,
              capturedRoutedWriterAuthorization?.routes.hasExecutionWriter == true,
              agentMode != .plan, let session = sendSessionID, scope.owner.sessionID.utf8.elementsEqual(session.utf8),
              capturedProjectRoot.hasPrefix("/"), !capturedProjectRoot.utf8.contains(0),
              capturedToolRoot.utf8.elementsEqual(capturedProjectRoot.utf8),
              scope.owner.storedDirectory.utf8.elementsEqual(capturedProjectRoot.utf8),
              scope.owner.storedProjectID.utf8.elementsEqual(capturedProjectRoot.utf8) else { return nil }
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
        handoff: ProjectContinuationHandoff?, knownNotice: Message?,
        capturedRoutedRegistry: CapturedRoutedProjectRegistryWitness? = nil
    ) -> Bool {
        let phases = appState.environment.turnPhases
        guard !Task.isCancelled, phases.isActive(turn), !phases.isOrdinaryTerminalReserved(turn),
              let predecessor, let capturedToolRoot, capturedToolRoot.hasPrefix("/"),
              !capturedToolRoot.utf8.contains(0),
              turn.sessionID?.utf8.elementsEqual(predecessor.owner.sessionID.utf8) == true
        else { return false }
        let owner = predecessor.owner
        if let capturedRoutedRegistry {
            guard capturedRoutedRegistry.owner == owner, capturedRoutedRegistry.storage == predecessor.storage,
                  (try? appState.databaseBridge.db.isRoutedProjectRegistryCurrent(capturedRoutedRegistry)) == true // best-effort: any unavailable registry denies actual captured routed tools
            else { return false }
        }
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

    /// - Input: the actual target, original routed rotation, registered scope and exact current attempt.
    /// - Output: no value on admission; throws before a changed route or owner can dispatch.
    /// - What: no mutable UI backup or unrelated selected chat may authorize the captured route.
    /// - Dependencies: original targets, registry receipt and direct captured scope.
    @MainActor func authorizeCapturedRoutedDispatch(_ target: RotationTarget,
        registry: CapturedRoutedProjectRegistryWitness?, targets: [RotationTarget]?,
        turn: TurnPhaseCenter.Turn, toolRoot: String?, predecessor: OrdinaryStoredHistoryScope?) throws {
        guard let registry else { return }
        guard targets?.contains(where: { CapturedRoutedWriterRoutes.same($0, target) }) == true,
              capturedDirectToolScopeIsCurrent(turn: turn, capturedToolRoot: toolRoot, isProjectless: false,
                predecessor: predecessor, preparedOrdinary: nil, handoff: nil, knownNotice: nil,
                capturedRoutedRegistry: registry) else { throw DirectRouteInvalidated() }
    }
}
