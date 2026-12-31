import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// - Input: before draft clear or detach, existing saved predecessor, original plain text and attachments.
    /// - Output: provisional local guidance identity, never a send.
    /// - What: initial primary mounted scene, saved chat, single direct route, text only.
    /// - Dependencies: existing command presentation owner and capture scope.
    @MainActor func captureComposerTaskGuidance(predecessor: OrdinaryStoredHistoryScope?,
                                                prompt: String, files: [FileInfo],
                                                images: [ClipboardImage]) -> ComposerTaskGuidanceCapture? {
        guard files.isEmpty, images.isEmpty, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/"), let predecessor,
              let scope = composerTaskGuidanceScope(predecessor: predecessor, taskID: UUID(), prompt: prompt)
        else { return nil }
        return ComposerTaskGuidanceCapture.capture(scope: scope, prompt: prompt)
    }

    /// - Input: exact retained saved predecessor and original preassigned task ID.
    /// - Output: live scope for only the current mounted primary composer.
    /// - What: reobserve exact IDs, visits, generation, mode and route; no replacement target.
    /// - Dependencies: commandPresentationOwner and actual route resolution.
    @MainActor func composerTaskGuidanceScope(predecessor: OrdinaryStoredHistoryScope,
                                              taskID: UUID, prompt: String,
                                              inheritedStage: TaskGuidanceStageContext? = nil,
                                              serveRouteIdentity: TaskGuidanceOwnerReceipt.RouteIdentity? = nil) -> TaskGuidanceOwnerReceipt.Scope? {
        guard workspacePanelVisibility?.isPrimaryBacked == true,
              appState.modelRoutingConfiguration.mode == .single,
              let presentation = commandPresentationOwner(),
              presentation.storage == predecessor.storage,
              presentation.scope.chatID?.utf8.elementsEqual(predecessor.owner.sessionID.utf8) == true,
              presentation.scope.chatDirectory?.utf8.elementsEqual(predecessor.owner.storedDirectory.utf8) == true,
              let root = ComposerTaskGuidanceCapture.savedRoot(projectID: presentation.scope.projectID,
                  projectPath: presentation.scope.projectPath, owner: predecessor.owner),
              let route = serveRouteIdentity ?? composerTaskGuidanceRouteIdentity(),
              serveRouteIdentity == nil || route.kind == .serve
        else { return nil }
        let owner = TaskGuidanceProfileSelection.ContinuationOwner(sceneID: presentation.sceneID,
            sceneVisit: presentation.attachmentID, feedVisit: presentation.feedVisitID,
            databaseVisit: presentation.storage.generation.guidanceVisitIdentity,
            sessionID: Data(predecessor.owner.sessionID.utf8), projectRoot: root.value, taskID: taskID)
        let stage = inheritedStage ?? ComposerTaskGuidanceCapture.initialStage(
            projectRoot: root.value, prompt: prompt, mode: appState.agentMode)
        let stack = composerOwnedStack(predecessor: predecessor, root: root, prompt: prompt,
                                      stage: stage, inheritedStage: inheritedStage)
        return TaskGuidanceOwnerReceipt.Scope(owner: owner,
            backendProjectEpoch: presentation.backendVisit.projectOwnershipEpoch,
            backendChatEpoch: presentation.backendVisit.chatOwnershipEpoch,
            bridge: presentation.bridgeIdentity, storedOwner: predecessor.owner,
            storage: presentation.storage, contextMode: appState.effectiveContextMode,
            agentMode: appState.agentMode, route: route,
            stage: stage, verifiedStack: stack?.verifiedStack, stackEvidence: stack)
    }

    /// - Input: current exact saved project, literal authored request and existing phase applicability.
    /// - Output: an opaque same-owner stack witness, or none without a filesystem lookup for casual discussion.
    /// - What: only engineering requests and exact typed continuation candidates inspect fixed existing manifests.
    /// - Dependencies: bounded read-only owner/index evidence; no body selection, permissions or tool use.
    @MainActor private func composerOwnedStack(predecessor: OrdinaryStoredHistoryScope,
        root: ComposerTaskGuidanceCapture.SavedRoot, prompt: String, stage: TaskGuidanceStageContext,
        inheritedStage: TaskGuidanceStageContext?) -> ProjectStackMetadataEvidence? {
        guard root.value != nil, stage.scope != .newProduct else { return nil }
        let profile = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt,
            mode: appState.agentMode, isSoftwareProject: true).recommendedProfile
        switch profile {
        case .conversation, .brainstorm, .research, .deepResearch:
            guard stage.scope != .none || inheritedStage != nil
                    || TaskGuidanceLineageRecord.isEligibleContinuationRequest(prompt) else { return nil }
        default: break
        }
        // A bare phrase such as "go on" must not become a Go technology hint.
        let stackPrompt = TaskGuidanceLineageRecord.isEligibleContinuationRequest(prompt) ? "continue task" : prompt
        return try? ProjectStackMetadataEvidence.observeOwned(scope: predecessor, prompt: stackPrompt, // best-effort: unknown stack remains unknown, not a send requirement.
            database: appState.databaseBridge.db)
    }

    /// - Input: original capture and actual preparation identity before the existing append.
    /// - Output: same capture only when all frozen and newly observed identities agree.
    /// - What: deny stale/foreign guidance, without changing legacy send admission.
    /// - Dependencies: actual scope, route, mode, prompt and target.
    @MainActor func admitComposerTaskGuidance(_ capture: ComposerTaskGuidanceCapture?,
                                               predecessor: OrdinaryStoredHistoryScope?, sessionID: String?,
                                               prompt: String, route: CapturedDirectRoute, modelID: String,
                                               contextMode: ContextMode, agentMode: AgentMode,
                                               projectRoot: String) -> ComposerTaskGuidanceCapture? {
        guard let capture, let predecessor,
              capture.matchesPayload(text: prompt, sessionID: sessionID, hasAttachments: false),
              let current = composerTaskGuidanceScope(predecessor: predecessor,
                  taskID: capture.pending.scope.owner.taskID, prompt: prompt),
              current.contextMode == contextMode, current.agentMode == agentMode,
              current.owner.projectRoot == (projectRoot.isEmpty ? nil : Data(projectRoot.utf8)),
              TaskGuidanceOwnerReceipt.RouteIdentity(route: route.route,
                  providerID: route.providerID, modelID: modelID) == current.route,
              capture.pending.matchesBeforeAdmission(scope: current, userID: capture.userID, prompt: prompt)
        else { return nil }
        return capture
    }

    /// - Input: actual append ID and exact originally admitted composer capture.
    /// - Output: bounded authored proof only if actual persistence and current owner agree.
    /// - What: an unacknowledged UI row, changed owner or malformed/newer SQL row is not guidance.
    /// - Dependencies: MessageStore, current scope, bounded Storage reader.
    @MainActor func observeComposerTaskGuidance(_ capture: ComposerTaskGuidanceCapture?,
                                                 predecessor: OrdinaryStoredHistoryScope?,
                                                 appendedID: String?, prompt: String) -> ComposerTaskGuidanceCapture.Prepared? {
        guard let capture, let predecessor,
              appendedID?.utf8.elementsEqual(capture.userID.utf8) == true,
              !messageStore.hasUnsavedHistoryChanges,
              let current = composerTaskGuidanceScope(predecessor: predecessor,
                  taskID: capture.pending.scope.owner.taskID, prompt: prompt)
        else { return nil }
        return try? capture.prepare(scope: current, prompt: prompt, // best-effort: absent advisory proof cannot change legacy send admission.
            bridge: appState.databaseBridge)
    }

    /// - Input: current host settings in one synchronous actor segment.
    /// - Output: key-free direct route identity, or nil.
    /// - What: use the same resolver/inputs as DirectSendPreparation; retain no API key or grant.
    /// - Dependencies: SendRouteResolver, TaskGuidanceOwnerReceipt.RouteIdentity.
    @MainActor private func composerTaskGuidanceRouteIdentity() -> TaskGuidanceOwnerReceipt.RouteIdentity? {
        let provider = appState.selectedProviderID
        let model = appState.effectiveSelectedModel()
        return ComposerTaskGuidanceCapture.directRouteIdentity(provider: provider, model: model,
            serverConnected: appState.serverConnected, isACP: appState.isSelectedACPProvider,
            custom: appState.customProviders, local: LocalProviderLogic.load(defaults: appState.defaults),
            serverProviderIDs: appState.serverProviders.map(\.id))
    }
}
