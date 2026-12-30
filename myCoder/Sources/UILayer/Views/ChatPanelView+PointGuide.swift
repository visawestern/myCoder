import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Draft controls belong to one visit. Queued, automatic and ordinary turns
/// cannot implicitly opt an unrelated request into sending a reference.
struct PointGuideDraft: Equatable {
    let visit: WorkspaceSceneBackendVisit
    let sessionID: Data?
    let stack: String?
    let hasApprovedTopic: Bool
    let promptDigest: String
    let mode: ContextMode
    let agentMode: AgentMode

    /// - Input: whether a pinned first-party topic matched and the captured routing mode.
    /// - Output: true only when the actual single direct host can send an editorial supplement.
    /// - What: per-role routing offers optional inert metadata, not a misleading guide inclusion.
    /// - Dependencies: the same direct-route restriction used at preparation.
    static func offersEditorial(matchedTopic: Bool, routing: ModelRoutingMode) -> Bool {
        matchedTopic && routing == .single
    }

    var label: PointCopy { hasApprovedTopic ? .useGuide : .relatedGuides }

    /// - Input: the current draft's exact one-time toggle override.
    /// - Output: reviewed editorial default or an explicit metadata-only opt-in.
    /// - What: no different prompt, route mode, saved chat or visit can inherit an opt-in.
    /// - Dependencies: immutable draft identity.
    func includes(override: Self?) -> Bool {
        hasApprovedTopic ? override != self : override == self
    }

    /// - Input: user-selected checkbox value.
    /// - Output: retain only an override differing from the current draft default.
    /// - What: default never makes a newly eligible metadata search implicit.
    /// - Dependencies: the current draft's exact identity.
    func preferenceOverride(included: Bool) -> Self? { included == hasApprovedTopic ? nil : self }
}

extension ChatPanelView {
    var pointGuideDraft: PointGuideDraft? {
        let mode = appState.effectiveContextMode
        guard mode != .normal, !messageText.isEmpty, !appState.serverConnected,
              let workspace = appState.selectedWorkspace, !workspace.path.isEmpty,
              attachmentStore.attachedFiles.isEmpty, attachmentStore.attachedImages.isEmpty else { return nil }
        let topic = ReviewedLocalReferenceTopic.match(messageText, mode: mode)
        if topic == nil {
            // A bare new/queued task has no captured saved owner. Offer only
            // the explicit local metadata toggle for an established project chat.
            guard appState.selectedSession != nil, !appState.isLoading,
                  PointActualTaskMetadata.isDraftEligible(prompt: messageText, mode: mode,
                    agentMode: appState.agentMode) else { return nil }
        }
        let editorial = PointGuideDraft.offersEditorial(matchedTopic: topic != nil,
            routing: appState.modelRoutingConfiguration.mode)
        return .init(visit: appState.workspaceSceneBackendVisit, sessionID: appState.selectedSession.map { Data($0.id.utf8) },
                     stack: topic.map { $0.stackLabel + " · " + $0.approvedEditionLabel }, hasApprovedTopic: editorial,
                     promptDigest: PointRequestSnapshot.digest(messageText), mode: mode, agentMode: appState.agentMode)
    }

    @ViewBuilder var pointGuideControls: some View {
        if let draft = pointGuideDraft, !appState.isLoading {
            Toggle(isOn: Binding(get: { draft.includes(override: pointGuidePreferenceOverride) }, set: { included in
                guard pointGuideDraft == draft else { return }
                pointGuidePreferenceOverride = draft.preferenceOverride(included: included)
            })) {
                Text(verbatim: draft.label.text + (draft.stack.map { " · " + $0 } ?? ""))
                    .interfaceFont(size: 12, weight: .medium)
                    .foregroundStyle(Color.mimo.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .help(draft.hasApprovedTopic ? PointCopy.stackUnknown.text : PointCopy.localOnly.text)
            .accessibilityIdentifier("point.guide.include")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
        }
    }

    /// - Input: current local database generation when the point composer appears.
    /// - Output: the same workspace-owned library as the Skills settings tab.
    /// - What: warm the pinned local resources once, independently of sending.
    /// - Dependencies: existing coalescing seed actor and prepared database.
    func warmPointLibrary() async {
        guard !Task.isCancelled, appState.effectiveContextMode != .normal,
              !appState.serverConnected, appState.selectedWorkspace != nil else { return }
        let db = appState.databaseBridge.db
        guard let generation = db.startupReadReceipt else { return }
        do {
            let report = try await appState.environment.skillLibraryProvisioner.initializeReviewedLibrary(
                database: db, expectedGeneration: generation)
            if !report.isComplete { AppLog.append("Local reference library preparation incomplete") }
        } catch {
            AppLog.reportFailure("Prepare local reference library", error: error)
        }
    }

    /// - Input: the visible user action, its captured request and already compiled user text.
    /// - Output: bounded local reference receipts, optionally one approved editorial note.
    /// - What: never search against the wrong visit, an attachment or an implicit model turn.
    /// - Dependencies: live chat owner, exact user row, versioned index and context budget.
    func preparePointGuide(_ prepared: DirectSendPreparationResult, prompt: String, base: SendContextPreparation,
                           observation: RecordedContextCollectionFact?, system: String, limit: Int,
                           include: Bool?, records: [FileIndexRecord] = []) -> PointGuidePreparation.Result {
        let unchanged = PointGuidePreparation.Result(text: base.modelText)
        guard let include, base.onlyCurrentRequest, let observation, observation.enteredPointCollection,
              let visit = prepared.collectionRecordingOwner?.visit,
              let user = prepared.appendedUserMessageID, let session = prepared.sendSessionID,
              let scope = PassiveRecordedFileJournalScope(sessionID: session, projectRoot: prepared.capturedProjectRoot,
                                                          workspaceRoot: appState.selectedWorkspace?.path),
              !Task.isCancelled, stillOwnsPointSelection(prepared),
              appState.effectiveContextMode == prepared.collectionMode else { return unchanged }
        let db = appState.databaseBridge.db
        let selection = appState.presentation.projectlessBindingSelectionGeneration
        let snapshot = PointRequestSnapshot(requestID: prepared.messageID, userID: user, assistantID: prepared.assistantID,
            mode: prepared.collectionMode, recordedAt: observation.observedAt, sessionID: session,
            projectRoot: scope.projectRoot, prompt: prompt, materials: [], sources: [], omitted: 0)
        do {
            guard db.pointMemoryOwnerProof(scope: scope, expectedGeneration: visit.generation,
                        requestUserID: user) == .requestOwnerMatched,
                  let revision = try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: visit.generation),
                  let owner = PointSkillRecommendationProjection.Owner(snapshot: snapshot, scope: scope,
                    userID: user, prompt: prompt, observation: observation, taskScope: .reviewedBenignDevelopment,
                    generation: visit.generation, sceneID: visit.sceneID, selectionVisit: selection,
                    feedVisit: visit.feedVisitID, bridgeIdentity: visit.bridgeIdentity, catalogRevision: revision,
                    catalogPresentationRevision: UUID()) else { return unchanged }
            return try PointGuidePreparation.prepare(prompt: prompt, base: base, system: system, limit: limit,
                database: db, owner: owner, includeNote: include,
                actualMetadataScope: prepared.ordinaryPredecessorScope, actualRecords: records,
                agentMode: prepared.agentMode,
                allowSupplement: prepared.capturedRoutingMode == .single
                    && prepared.ordinaryPredecessorScope != nil
                    && prepared.projectContinuationHandoff == nil
                    && prepared.collectionRecordingOwner?.materialPresentation != nil) {
                    guard !Task.isCancelled, stillOwnsPointSelection(prepared),
                          appState.effectiveContextMode == prepared.collectionMode,
                          selection == appState.presentation.projectlessBindingSelectionGeneration,
                          let row = messageStore.messages(in: session).last(where: { $0.id.utf8.elementsEqual(user.utf8) }),
                          prepared.collectionRecordingOwner?.identifies(row) == true,
                          owner.matchesPrompt(row.content) else { return nil }
                    return owner
                }
        } catch {
            AppLog.reportFailure("Read approved local guide", error: error)
            return unchanged
        }
    }
}
