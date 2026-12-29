import Foundation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

package struct ProjectContinuationHandoff: Sendable {
    let tail: ProjectContinuationStoredTail
    let turns: [ChatHistoryBuilder.Turn]
    let visit: ContextCollectionRecordingVisit
    let previousTurn: TurnPhaseCenter.Turn?
    let mode: ContextMode
}

extension ChatPanelView {
    /// - Input: captured explicit non-normal request, exact project chat and optional optimistic current row.
    /// - Output: typed bounded predecessor evidence with its exact visit, or nil.
    /// - What: uses the real persisted project tail, never the loaded viewport,
    ///   selected workspace fallback or current active model output.
    /// - Dependencies: prepared exact owner, scene/feed visit and bounded asynchronous storage reader.
    @MainActor
    func scopedProjectContinuationPrior(mode: ContextMode, prompt: String,
                                        sessionID: String?, sessionDirectory: String,
                                        currentUserID: String?) async -> ProjectContinuationHandoff? {
        guard mode != .normal, ProjectContinuationEvidence.isExplicitContinuation(prompt),
              let sessionID, !sessionID.isEmpty, sessionDirectory.hasPrefix("/"),
              appState.selectedSession?.id.utf8.elementsEqual(sessionID.utf8) == true,
              appState.selectedSession?.directory.utf8.elementsEqual(sessionDirectory.utf8) == true,
              messageStore.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              !appState.environment.isBusyInAnotherWindow(sessionID)
        else { return nil }
        let phases = appState.environment.turnPhases
        let previousTurn = phases.turn(for: sessionID)
        if let previousTurn, phases.isActive(previousTurn) { return nil }
        let bridge = appState.databaseBridge
        guard (messageStore.dbBridge as? DatabaseBridge) === bridge,
              let generation = bridge.db.startupReadReceipt
        else { return nil }
        guard let visit = contextCollectionRecordingVisit(sessionID: sessionID, projectRoot: sessionDirectory)
        else { return nil }
        do {
            let scope = try await bridge.prepareOrdinaryHistoryScope(sessionID: sessionID,
                expectedDirectory: sessionDirectory, expectedGeneration: generation)
            let tail = try await bridge.prepareProjectContinuationTail(owner: scope.owner, expectedStorage: scope.storage)
            guard !Task.isCancelled, appState.effectiveContextMode == mode,
                  contextCollectionRecordingVisit(sessionID: sessionID, projectRoot: sessionDirectory) == visit,
                  appState.selectedSession?.id.utf8.elementsEqual(sessionID.utf8) == true,
                  appState.selectedSession?.directory.utf8.elementsEqual(sessionDirectory.utf8) == true,
                  messageStore.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
                  phases.turn(for: sessionID) == previousTurn,
                  !appState.environment.isBusyInAnotherWindow(sessionID),
                  appState.databaseBridge === bridge, (messageStore.dbBridge as? DatabaseBridge) === bridge,
                  bridge.db.localCommandStorageStamp(expectedGeneration: generation) == scope.storage,
                  tail.owner == scope.owner, tail.storage == scope.storage,
                  visit.scope.projectID?.utf8.elementsEqual(tail.owner.storedProjectID.utf8) == true
            else { return nil }
            let turns = ProjectContinuationEvidence.prior(prompt, mode: mode, rows: tail.rows, currentID: currentUserID)
            guard !turns.isEmpty else { return nil }
            return .init(tail: tail, turns: turns, visit: visit, previousTurn: previousTurn, mode: mode)
        } catch {
            // Missing/unreadable/retired scope is absent evidence, never a
            // substitute from another loaded history window or user account.
            return nil
        }
    }
    /// - Input: actual capture carried through asynchronous nonordinary planning/compilation.
    /// - Output: true for absent handoff or the exact still-current bounded source.
    /// - What: reject an A→B→A visit, active successor, changed persisted row
    ///   or storage owner before sending a pack containing the historical draft.
    /// - Dependencies: typed handoff, actual database and exact recording visit.
    @MainActor
    func admitPreparedProjectContinuation(_ prepared: DirectSendPreparationResult) async -> Bool {
        guard let handoff = prepared.projectContinuationHandoff else { return true }
        let session = handoff.tail.owner.sessionID
        // This exact physical-history check is installed on compatible direct
        // transport only. Other route families may not receive a typed draft.
        if prepared.capturedRoute.primary != nil, appState.modelRoutingConfiguration.mode != .perRole,
           prepared.collectionMode == handoff.mode, await isProjectContinuationHandoffCurrent(handoff) { return true }
        // No model request can carry old draft evidence after its source
        // changed. Do not attach a notice to a different selected chat.
        appState.endContextCompilation(sessionID: prepared.sendSessionID)
        if appState.selectedSession?.id.utf8.elementsEqual(session.utf8) == true {
            appState.shellActionNotice = L.t("Chat storage is unavailable. Try again later.")
        }
        return false
    }

    /// - Input: optional handoff bound to an exact prior row, visit and phase.
    /// - Output: true for absent evidence or a fresh exact owner-scoped read.
    /// - What: validate immediately before every model dispatch, including hidden
    ///   planner retry/route, without changing presentation or granting authority.
    /// - Dependencies: typed handoff and bounded SQLite tail comparison.
    @MainActor
    func isProjectContinuationHandoffCurrent(_ handoff: ProjectContinuationHandoff?) async -> Bool {
        guard let handoff else { return true }
        let tail = handoff.tail
        let bridge = appState.databaseBridge
        let session = tail.owner.sessionID
        let root = tail.owner.storedDirectory
        let phases = appState.environment.turnPhases
        let current = handoff.mode != .normal
            && handoff.visit == contextCollectionRecordingVisit(sessionID: session, projectRoot: root)
            && phases.turn(for: session) == handoff.previousTurn
            && handoff.previousTurn.map { phases.isActive($0) } != true
        guard current, await bridge.isProjectContinuationTailCurrent(tail),
              !Task.isCancelled, appState.databaseBridge === bridge,
              (messageStore.dbBridge as? DatabaseBridge) === bridge,
              handoff.visit == contextCollectionRecordingVisit(sessionID: session, projectRoot: root),
              phases.turn(for: session) == handoff.previousTurn,
              handoff.previousTurn.map({ phases.isActive($0) }) != true,
              appState.effectiveContextMode == handoff.mode,
              !appState.environment.isBusyInAnotherWindow(session)
        else { return false }
        return true
    }

    /// - Input: captured continuation, new same-owner active turn and optional exact host notice.
    /// - Output: true only when the original persisted evidence and actual appended boundary still agree.
    /// - What: physical direct authorization runs immediately before each POST, after quota/retry awaits;
    ///   the new assistant row is allowed only as the exact same active attempt's suffix.
    /// - Dependencies: exact scene/DB visit, phase center and bounded synchronous SQLite validation.
    @MainActor
    func isProjectContinuationDispatchCurrent(_ handoff: ProjectContinuationHandoff?,
                                               turn: TurnPhaseCenter.Turn, knownNotice: Message?) -> Bool {
        guard let handoff else { return true }
        let session = handoff.tail.owner.sessionID
        let root = handoff.tail.owner.storedDirectory
        let phases = appState.environment.turnPhases
        let bridge = appState.databaseBridge
        guard turn.sessionID?.utf8.elementsEqual(session.utf8) == true,
              let assistant = turn.assistantID, !assistant.isEmpty,
              turn != handoff.previousTurn, phases.isActive(turn),
              handoff.mode == appState.effectiveContextMode, handoff.mode != .normal,
              appState.modelRoutingConfiguration.mode != .perRole,
              handoff.visit == contextCollectionRecordingVisit(sessionID: session, projectRoot: root),
              !appState.environment.isBusyInAnotherWindow(session),
              (messageStore.dbBridge as? DatabaseBridge) === bridge
        else { return false }
        return bridge.db.isProjectContinuationTailCurrentForDispatch(handoff.tail,
            assistantID: assistant, knownNotice: knownNotice)
    }

    /// - Input: exact new turn after unsupported or changed continuation route.
    /// - Output: none; terminal host-only failure and same-owner buffer cleanup.
    /// - What: refuse to send the typed draft where no physical validation is installed.
    /// - Dependencies: MessageStore and exact TurnPhaseCenter delivery.
    @MainActor
    func failProjectContinuationDispatch(_ turn: TurnPhaseCenter.Turn) {
        let reason = L.t("Chat storage is unavailable. Try again later.")
        _ = messageStore.deliverTerminalAssistantReply(for: turn, phases: appState.environment.turnPhases,
            finish: { appState.endGeneration($0, phase: .failed(reason: reason)) }) { row in
                row.content = reason
                row.isFinished = true
                row.setStreaming(false)
            }
        if currentAssistantTurn == turn, !appState.environment.turnPhases.isActive(turn) {
            currentAssistantTurn = nil
            currentAssistantMessageID = nil
            appState.isLoading = false
            streamingText = ""
        }
    }

}
