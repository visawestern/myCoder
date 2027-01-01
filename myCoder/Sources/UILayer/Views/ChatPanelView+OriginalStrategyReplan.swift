import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Short-lived UI capture retains the actual native scene/feed visit, not
/// only the process backend selection or a matching string session ID.
struct OriginalStrategyReplanComposerCapture {
    let consent: OriginalStrategyReplanCapture
    let presentation: ComposerCommandPresentationOwner
    let database: DatabaseBridge
    let scope: OrdinaryStoredHistoryScope
}

/// Explicit production inputs sampled from the same live composer. Keeping
/// this boundary independent of AppState allows a real native queue control
/// to verify it on owned SQLite without reading ambient app preferences.
@MainActor
struct OriginalStrategyReplanComposerState {
    let database: DatabaseBridge
    let store: ExpectedTaskStore
    let selected: ChatSession?
    let workspace: Workspace?
    let feedSessionID: String?
    let presentation: ComposerCommandPresentationOwner?
    let agentMode: AgentMode
    let contextMode: ContextMode
    let holdsQueuedMessage: Bool
    let draftText: String
    let draftHasAttachments: Bool
    let providerID: String
    let modelID: String
}

@MainActor
enum OriginalStrategyReplanComposerAdmission {
    /// - Input: actual composer origin, unmodified pending directive and exact live owner.
    /// - Output: opaque original capture, only before the same draft is cleared.
    /// - What: no copied/API/queue text, detached scene, wrong chat or stale DB/route can mint consent.
    /// - Dependencies: exact presentation receipt, original syntax, SQLite saved owner and route.
    static func capture(task: ExpectedTask, origin: ComposerSendProvenance, plainRequest: Bool,
                        state: OriginalStrategyReplanComposerState) -> OriginalStrategyReplanComposerCapture? {
        guard origin == .composerHuman, plainRequest, state.agentMode == .build,
              state.contextMode == .orchestrator, !state.holdsQueuedMessage,
              StrategyExplicitReplanIntent.matches(task.text), task.files.isEmpty, task.images.isEmpty,
              state.draftText.utf8.elementsEqual(task.text.utf8), !state.draftHasAttachments,
              state.store.ownsDatabase(state.database), let presentation = state.presentation,
              presentation.bridgeIdentity == ObjectIdentifier(state.database),
              let selected = state.selected, selected.id.utf8.elementsEqual(task.sessionID.utf8),
              state.feedSessionID?.utf8.elementsEqual(task.sessionID.utf8) == true,
              presentation.scope.chatID?.utf8.elementsEqual(task.sessionID.utf8) == true
        else { return nil }
        let bridge = state.database, generation = presentation.storage.generation
        do {
            let scope = try bridge.db.readOrdinaryHistoryScope(sessionID: task.sessionID,
                expectedDirectory: selected.directory, expectedGeneration: generation)
            guard scope.storage == presentation.storage,
                  ExpectedTaskIntakeLogic.visibleOwnerMatches(taskSessionID: task.sessionID, selected: selected,
                    feedSessionID: state.feedSessionID, workspace: state.workspace, owner: scope.owner)
            else { return nil }
            let persisted = try bridge.db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil, expectedGeneration: generation)
            guard let consent = try OriginalStrategyReplanCapture.capture(source: .directComposerHuman,
                plainRequest: plainRequest, task: task, database: bridge, scope: scope, persisted: persisted),
                ExpectedTaskIntakeLogic.savedRouteMatches(consent.route, selected: selected,
                    providerID: state.providerID, modelID: state.modelID),
                bridge.db.localCommandStorageStamp(expectedGeneration: generation) == presentation.storage
            else { return nil }
            return .init(consent: consent, presentation: presentation, database: bridge, scope: scope)
        } catch {
            return nil
        }
    }

    /// - Input: before-clear capture, same uninserted task and freshly sampled actual composer state.
    /// - Output: true only after the original pending task and consent bind in one checked insert.
    /// - What: no changed scene/feed, A→B→A, route replacement or failed insertion may reuse it.
    /// - Dependencies: exact mounted receipt and atomic store insertion before draft clear.
    @discardableResult
    static func admit(_ captured: OriginalStrategyReplanComposerCapture?, task: ExpectedTask,
        currentState: () -> OriginalStrategyReplanComposerState, clearOriginalDraft: () -> Void) -> Bool {
        let state = currentState()
        guard let captured, state.presentation == captured.presentation,
              state.contextMode == .orchestrator, state.agentMode == .build,
              state.draftText.utf8.elementsEqual(task.text.utf8), !state.draftHasAttachments, !state.holdsQueuedMessage,
              state.database === captured.database, state.store.ownsDatabase(captured.database),
              let selected = state.selected, selected.id.utf8.elementsEqual(task.sessionID.utf8),
              state.feedSessionID?.utf8.elementsEqual(task.sessionID.utf8) == true,
              ExpectedTaskIntakeLogic.savedRouteMatches(captured.consent.route, selected: selected,
                  providerID: state.providerID, modelID: state.modelID)
        else { return false }
        guard state.store.addPreparedOriginalStrategyReplan(task, capture: captured.consent) else { return false }
        // Publication can reenter navigation/draft editing. Clear only the original mounted draft.
        let after = currentState()
        if after.presentation == captured.presentation, after.database === captured.database,
           after.selected?.id.utf8.elementsEqual(task.sessionID.utf8) == true,
           after.feedSessionID?.utf8.elementsEqual(task.sessionID.utf8) == true,
           after.draftText.utf8.elementsEqual(task.text.utf8), !after.draftHasAttachments, !after.holdsQueuedMessage {
            clearOriginalDraft()
        }
        return true
    }
}

extension ChatPanelView {
    /// Actual selected composer, full native scene/feed receipt and exact route.
    @MainActor private var originalStrategyComposerState: OriginalStrategyReplanComposerState {
        .init(database: appState.databaseBridge, store: appState.environment.expectedTasks,
            selected: appState.selectedSession, workspace: appState.selectedWorkspace,
            feedSessionID: messageStore.currentSessionID, presentation: commandPresentationOwner(),
            agentMode: appState.agentMode, contextMode: appState.effectiveContextMode,
            holdsQueuedMessage: composerHoldsQueuedMessage, draftText: messageText,
            draftHasAttachments: !attachmentStore.attachedFiles.isEmpty || !attachmentStore.attachedImages.isEmpty,
            providerID: appState.selectedProviderID, modelID: appState.effectiveSelectedModel())
    }

    /// - Input: actual original before-clear directive and send provenance.
    /// - Output: one captured native composer consent or nil.
    /// - What: retain only the exact still-admitted mounted origin.
    /// - Dependencies: production original strategy admission and composer owner recheck.
    @MainActor func captureOriginalStrategyReplan(task: ExpectedTask, origin: ComposerSendProvenance,
        plainRequest: Bool) -> OriginalStrategyReplanComposerCapture? {
        guard let captured = OriginalStrategyReplanComposerAdmission.capture(task: task, origin: origin,
            plainRequest: plainRequest, state: originalStrategyComposerState),
              commandPresentationOwner() == captured.presentation else { return nil }
        return captured
    }

    /// - Input: exact already validated idle direct user draft and saved chat target.
    /// - Output: actual accepted expected-task admission, or retained draft on refusal/busy.
    /// - What: independent typed review before normal send reservation; no hidden ordinary mutation fallback.
    /// - Dependencies: original composer capture, saved worker route and task store.
    @MainActor func sendIdleOriginalStrategyReplan(targetSessionID: String?) -> ComposerSendAdmission {
        let environment = appState.environment
        guard let session = targetSessionID, !session.isEmpty, !appState.isLoading,
              !environment.workspaceActivity.hasReservation(session, for: environment.turnPhases)
        else { return .busy }
        let store = environment.expectedTasks
        let limits = environment.expectedTaskDispatcher.limits
        let active = store.tasks(for: session).filter { OrchestratorIntakeLogic.activeStatuses.contains($0.status) }
        guard active.count < min(limits.maxParallel, limits.maxPerChat) else { return .busy }
        let task = ExpectedTask(sessionID: session, text: messageText)
        guard let captured = captureOriginalStrategyReplan(task: task, origin: .composerHuman, plainRequest: true),
              ExpectedTaskWorkerRoute.capture(view: self, scope: captured.scope, route: captured.consent.route,
                mode: .build) != nil,
              captureOwnedInternalReviewRoutes() != nil
        else {
            appState.shellActionNotice = L.t("The original chat or model changed. The draft was not sent.")
            return .refused
        }
        return admitPreparedOriginalStrategyReplan(task: task, captured: captured)
    }

    /// - Input: original busy or idle directive and before-clear owner capture.
    /// - Output: accepted only after the same exact pending task INSERT and receipt commit together.
    /// - What: ignored/refused/rewritten insert cannot clear the genuine draft, and publication cannot clear a later owner.
    /// - Dependencies: checked original store insertion and exact original UI visit.
    @MainActor func admitPreparedOriginalStrategyReplan(task: ExpectedTask,
        captured: OriginalStrategyReplanComposerCapture?) -> ComposerSendAdmission {
        let admitted = OriginalStrategyReplanComposerAdmission.admit(captured, task: task,
            currentState: { originalStrategyComposerState }, clearOriginalDraft: {
                pointGuidePreferenceOverride = nil
                messageText = ""
                clearDraft()
                attachmentStore.clear()
                restoreStashedDraftIfNeeded()
            })
        guard admitted else {
            appState.shellActionNotice = L.t("The original chat or model changed. The draft was not sent.")
            return .refused
        }
        assessExpectedTask(task)
        return .accepted
    }

}
