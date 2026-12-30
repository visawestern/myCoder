import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Actual commit-and-ack callback for the final queued user append segment.
package typealias QueuedDirectUserAdmission = @MainActor (Message, OrdinaryStoredHistoryScope) -> Bool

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
    /// - Input: exact originally saved force-send target.
    /// - Output: nil when work belongs elsewhere or its Stop owner is unknown; otherwise whether Stop is needed.
    /// - What: guard the global Stop/abort path before reservation, including preparation before a phase.
    /// - Dependencies: exact phase/reservation/context owners, visible headless Stop precedence.
    @MainActor func forceQueuedInterruptionAdmission(target: String) -> Bool? {
        let environment = appState.environment
        let phases = environment.turnPhases
        guard phases.phase(for: nil)?.isActive != true else { return nil }
        let activeTurn = currentAssistantTurn.flatMap { phases.isActive($0) ? $0 : nil }
        var owners = Array(phases.activeSessionIDs) + Array(appState.contextCompilingSessionIDs)
            + environment.workspaceActivity.reservedSessionIDs(for: phases)
        if let activeTurn { owners.append(activeTurn.sessionID ?? "") }
        let visible = messageStore.currentSessionID ?? appState.selectedSession?.id
        if let visible, environment.headlessTurns.isRunning(visible) { owners.append(visible) }
        let hasActiveWork = !owners.isEmpty || phases.hasActiveTurn || appState.isLoading || appState.isCompilingContext
        if hasActiveWork, activeTurn == nil, currentAssistantMessageID != nil { return nil }
        // Without a bound active turn Stop falls back to the visible chat.
        if hasActiveWork, activeTurn == nil, visible?.utf8.elementsEqual(target.utf8) != true { return nil }
        guard ForcedSendOrderingLogic.canInterruptSavedChat(target: target, observedOwners: owners,
            hasActiveWork: hasActiveWork) else { return nil }
        return hasActiveWork
    }

    /// - Input: Exact queued item, claim, prepared new human row and captured saved-chat scope.
    /// - Output: True only after that same row has committed and the claim was acknowledged.
    /// - What: Both automatic and force-send use the same durable intake; failure retains
    ///   the pending item and never starts a model request.
    /// - Dependencies: MessageQueue.appendCommittedQueuedUser and localized failure copy.
    @MainActor func admitCommittedQueuedHuman(_ message: Message, item: QueuedMessage,
        claim: MessageQueue.ProcessingClaim, scope: OrdinaryStoredHistoryScope) -> Bool {
        let outcome = messageQueue.appendCommittedQueuedUser(message, item: item, claim: claim,
            scope: scope, history: messageStore, expectedTasks: appState.environment.expectedTasks)
        if outcome == .committedAndAcknowledged { return true }
        if outcome == .committedWithoutAcknowledgement || messageQueue.canAcknowledgeProcessing(claim) {
            appState.shellActionNotice = OrdinaryHistoryFailureCopy.queuedAppendHeld(appState.appLanguage,
                committed: outcome == .committedWithoutAcknowledgement)
            appState.shellActionNoticeTone = .warning
        }
        return false
    }

    /// - Input: Exact chat to which the successor would belong.
    /// - Output: Coherent stored scope, or nil for an unsaved new chat.
    /// - What: Check local and sibling writers plus durable unknown state before consuming work.
    /// - Dependencies: OrdinarySuccessorAdmission, selected session registry.
    @MainActor func captureSettledOrdinaryPredecessor(sessionID: String?, prepareProjectMemory: Bool = true)
        throws -> OrdinaryStoredHistoryScope? {
        let directory = sessionID.flatMap { id in
            appState.sessions.first { $0.id.utf8.elementsEqual(id.utf8) }?.directory
        }
        let bridge = appState.databaseBridge
        let phases = appState.environment.turnPhases
        let activity = appState.environment.workspaceActivity
        let settled = try OrdinarySuccessorAdmission.capture(sessionID: sessionID, directory: directory,
            bridge: bridge, store: messageStore, phases: phases, activity: activity)
        guard prepareProjectMemory, let settled, settled.owner.storedDirectory.hasPrefix("/") else { return settled }
        let route = SendRouteResolver.route(selectedProviderID: appState.selectedProviderID,
            selectedModel: appState.effectiveSelectedModel(), serverConnected: appState.serverConnected,
            isACP: appState.isSelectedACPProvider, customProviders: appState.customProviders,
            localProviders: LocalProviderLogic.load(defaults: appState.defaults),
            serverProviderIDs: appState.serverProviders.map(\.id), credentialLookup: nil)
        let prepared: OrdinaryStoredHistoryScope
        if case .openAICompatible = route {
            prepared = try bridge.db.prepareDirectProjectNamespace(before: settled)
        } else if ContextModeLogic.collectsPointContext(appState.effectiveContextMode) {
            prepared = try bridge.db.prepareDirectProjectMemory(before: settled)
        } else { return settled }
        try OrdinarySuccessorAdmission.recheck(prepared, sessionID: sessionID, bridge: bridge,
            store: messageStore, phases: phases, activity: activity)
        return prepared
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
            _ = try captureSettledOrdinaryPredecessor(sessionID: sessionID, prepareProjectMemory: false)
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
