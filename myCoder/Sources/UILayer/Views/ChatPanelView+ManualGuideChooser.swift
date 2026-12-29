import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// A cheap UI observation key only; it cannot authorize a database read.
private struct ManualGuideComposerVisit: Equatable {
    let scene: UUID?
    let attachment: UUID?
    let primary: Bool
    let localSceneVisit: UUID?
    let localSceneScope: WorkspaceSceneSelectionScope?
    let backend: WorkspaceSceneBackendVisit
    let feed: UUID
    let bridge: ObjectIdentifier
    let generation: DatabaseStartupReadReceipt?
    let session: Data?
    let eligible: Bool
    let language: AppLanguage
}

/// The sheet is owned by the actual composer view, not Settings or a global bus.
@MainActor
private struct ManualGuideComposerLauncher: View {
    let visit: ManualGuideComposerVisit
    let database: DatabaseManager
    let chatTitle: String
    let language: AppLanguage
    let currentOwner: @MainActor () -> ComposerCommandPresentationOwner?
    let currentVisit: @MainActor () -> ManualGuideComposerVisit
    @State private var openVisit = UUID()
    @State private var opening = false
    @State private var unavailable = false
    @State private var chooser: ManualGuideChooserSession?
    @State private var openedForVisit: ManualGuideComposerVisit?
    @State private var task: Task<Void, Never>?
    private var labels: ManualGuideChooserLabels { .localized(language) }

    var body: some View {
        HStack {
            Button(labels.title) { open() }
                .disabled(!visit.eligible || opening)
                .help(labels.description)
                .accessibilityIdentifier("manual.guide.open")
            if opening { ProgressView().controlSize(.small) }
            if unavailable { Text(verbatim: labels.unavailable).font(.caption) }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .sheet(item: $chooser, onDismiss: { revoke() }) { selected in
            ManualGuideChooserView(session: selected, currentOwner: currentOwner,
                canDisplayPrepared: {
                    // A cheap view-state key, not a per-frame SQLite lookup.
                    openedForVisit?.eligible == true && openedForVisit == currentVisit()
                })
        }
        .onChange(of: visit) { _, _ in revoke() }
        .onDisappear { revoke() }
    }

    /// - Input: explicit current composer button activation.
    /// - Output: chooser opened only after its exact local chat proof returns.
    /// - What: no catalog import, draft read/write or provider request.
    /// - Dependencies: live scene owner and bounded off-actor storage witness.
    private func open() {
        guard visit.eligible, visit == currentVisit(), !opening, chooser == nil, let owner = currentOwner(),
              let scope = ManualGuideChatPreviewScope(sessionID: owner.scope.chatID, projectID: owner.scope.projectID,
                projectRoot: owner.scope.projectPath, sessionDirectory: owner.scope.chatDirectory) else { return }
        let token = UUID(), capturedVisit = visit
        openVisit = token
        opening = true
        unavailable = false
        let database = self.database, storage = owner.storage
        task = Task {
            let work = Task.detached(priority: .userInitiated) { () -> ManualGuideChatPreviewReceipt? in
                guard !Task.isCancelled else { return nil }
                do { return try database.captureManualGuideChatPreview(scope: scope, expectedStorage: storage) }
                catch { return nil }
            }
            let receipt = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, openVisit == token else { return }
            opening = false
            task = nil
            guard currentVisit() == capturedVisit, currentOwner() == owner else { return }
            guard let receipt, receiptIsCurrent(receipt),
                  let next = ManualGuideChooserSession(owner: owner, receipt: receipt,
                database: database, chatTitle: chatTitle, language: language) else {
                unavailable = true
                return
            }
            openedForVisit = capturedVisit
            chooser = next
        }
    }

    /// - Input: the just-read chooser receipt.
    /// - Output: true only while the same local storage visit remains current.
    /// - What: explicit presentation-time recheck, with unavailable reads denied.
    /// - Dependencies: exact injected database witness.
    private func receiptIsCurrent(_ receipt: ManualGuideChatPreviewReceipt) -> Bool {
        do { return try database.isManualGuideChatPreviewCurrent(receipt) }
        catch { return false }
    }

    /// - Input: view disappearance, scene change or sheet dismissal.
    /// - Output: old visit and all local read tasks revoked.
    /// - What: no stale callback can reopen a different chat's chooser.
    /// - Dependencies: local nonce and active session.
    private func revoke() {
        openVisit = UUID()
        task?.cancel()
        task = nil
        opening = false
        unavailable = false
        chooser?.close()
        chooser = nil
        openedForVisit = nil
    }
}

extension ChatPanelView {
    /// Only the existing saved, ordinary editable local composer can launch
    /// the read-only picker. No per-frame SQL lookup occurs in this property.
    private var manualGuideChooserEligible: Bool {
        guard !appState.isLoading, !appState.isCompilingContext, !appState.serverConnected,
              !messageStore.isLoadingMessages, !isRestoringDraft, queuedEditSessionID == nil,
              !composerHoldsQueuedMessage, workspacePanelVisibility?.livePresentationID != nil,
              let chat = messageStore.currentSessionID, !chat.isEmpty,
              WorkspaceSceneSelectionScope.sameBytes(chat, appState.selectedSession?.id),
              WorkspaceSceneSelectionScope.sameBytes(chat, draftComposerSessionID) else { return false }
        return SubagentChatAccessLogic.canCompose(appState.selectedSession)
            && !appState.environment.isBusyInAnotherWindow(chat)
    }

    /// - Input: live composed scene and feed state (memory only).
    /// - Output: a cheap invalidation key, never an authorization receipt.
    /// - What: observe current owner markers and prepared generation without reading SQLite.
    /// - Dependencies: scene attachment, backend/feed visits and connection receipt.
    private func manualGuideComposerVisit() -> ManualGuideComposerVisit {
        return .init(scene: passiveScrollSceneID, attachment: workspacePanelVisibility?.livePresentationID,
            primary: workspacePanelVisibility?.isPrimaryBacked == true,
            localSceneVisit: composerCommandSceneSelection?.selection?.visitID,
            localSceneScope: composerCommandSceneSelection?.selection?.snapshot.scope,
            backend: appState.workspaceSceneBackendVisit, feed: messageStore.partsHydrationVisitID,
            bridge: ObjectIdentifier(appState.databaseBridge), generation: appState.databaseBridge.db.startupReadReceipt,
            session: messageStore.currentSessionID.map { Data($0.utf8) },
            eligible: manualGuideChooserEligible, language: appState.appLanguage)
    }

    var manualGuideChooserEntry: some View {
        ManualGuideComposerLauncher(visit: manualGuideComposerVisit(), database: appState.databaseBridge.db,
            chatTitle: appState.selectedSession?.title ?? "", language: appState.appLanguage,
            currentOwner: {
                guard manualGuideChooserEligible else { return nil }
                return commandPresentationOwner()
            }, currentVisit: { manualGuideComposerVisit() })
    }
}
