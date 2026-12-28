import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Draft controls belong to one visit. Queued, automatic and ordinary turns
/// cannot implicitly opt an unrelated request into sending a reference.
struct PointGuideDraft: Equatable {
    let visit: WorkspaceSceneBackendVisit
    let sessionID: Data?
    let stack: String
    let hasApprovedTopic: Bool
}

extension ChatPanelView {
    var pointGuideDraft: PointGuideDraft? {
        let mode = appState.effectiveContextMode
        guard mode != .normal, !messageText.isEmpty, !appState.serverConnected,
              let workspace = appState.selectedWorkspace, !workspace.path.isEmpty,
              attachmentStore.attachedFiles.isEmpty, attachmentStore.attachedImages.isEmpty else { return nil }
        let topic = ReviewedLocalReferenceTopic.match(messageText, mode: mode)
        guard let stack = topic?.stackLabel ?? ReviewedLocalReferenceTopic.metadataQuery(messageText, mode: mode)?.stack
        else { return nil }
        return .init(visit: appState.workspaceSceneBackendVisit, sessionID: appState.selectedSession.map { Data($0.id.utf8) },
                     stack: stack, hasApprovedTopic: topic != nil)
    }

    @ViewBuilder var pointGuideControls: some View {
        if let draft = pointGuideDraft, !appState.isLoading {
            let label = draft.hasApprovedTopic ? PointCopy.useGuide : PointCopy.relatedGuides
            Toggle(isOn: Binding(get: { pointGuideExclusion != draft }, set: { included in
                guard pointGuideDraft == draft else { return }
                pointGuideExclusion = included ? nil : draft
            })) {
                Text(verbatim: label.text + " · " + draft.stack)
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
                           include: Bool?) -> PointGuidePreparation.Result {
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
                database: db, owner: owner, includeNote: include) {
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
