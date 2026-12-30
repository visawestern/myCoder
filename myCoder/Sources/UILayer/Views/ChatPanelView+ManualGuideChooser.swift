import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// A cheap UI observation key only; it cannot authorize a database read.
struct ManualGuideComposerVisit: Equatable {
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

/// Test-only observation of the actual launcher Button and its normal open
/// result. The isolated fixture never presents a native sheet.
@MainActor
struct ManualGuideLauncherNativeFixture {
    let button: @MainActor (UUID?, ManualGuideComposerVisit, PrimitiveButtonStyleConfiguration) -> Void
    let admitted: @MainActor (UUID) -> Void
    let opened: @MainActor (ManualGuideChooserSession) -> Void

    /// - Input: synthetic observation callbacks, not an action executor.
    /// - Output: an offscreen-only observation of the existing launcher.
    /// - What: unavailable outside a recognized test process.
    /// - Dependencies: TestRunDetector and actual native Button configuration.
    init(button: @escaping @MainActor (UUID?, ManualGuideComposerVisit, PrimitiveButtonStyleConfiguration) -> Void,
         admitted: @escaping @MainActor (UUID) -> Void,
         opened: @escaping @MainActor (ManualGuideChooserSession) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.button = button
        self.admitted = admitted
        self.opened = opened
    }
}

/// The sheet is owned by the actual composer view, not Settings or a global bus.
@MainActor
struct ManualGuideComposerLauncher: View {
    let visit: ManualGuideComposerVisit
    let database: DatabaseManager
    let chatTitle: String
    let language: AppLanguage
    let currentOwner: @MainActor () -> ComposerCommandPresentationOwner?
    let currentVisit: @MainActor () -> ManualGuideComposerVisit
    private let fixture: ManualGuideLauncherNativeFixture?
    private let currentDraft: (@MainActor () -> ManualGuideDraftTarget?)?
    private let applyDraft: (@MainActor (ComposerCommandPresentationOwner, ManualGuideDraftTarget, String, ManualGuideChatPreviewReceipt) -> Bool)?
    @State private var mountedVisit: UUID?
    @State private var openVisit = UUID()
    @State private var opening = false
    @State private var unavailable = false
    @State private var chooser: ManualGuideChooserSession?
    @State private var openedForVisit: ManualGuideComposerVisit?
    @State private var task: Task<Void, Never>?
    private var labels: ManualGuideChooserLabels { .localized(language) }

    /// - Input: current exact view witnesses and optional in-memory test-only observation.
    /// - Output: ordinary launcher or a synthetic launcher with native sheet suppressed.
    /// - What: the real Button and admission logic are identical in either presentation.
    /// - Dependencies: explicit local database and existing owner/visit callbacks.
    init(visit: ManualGuideComposerVisit, database: DatabaseManager, chatTitle: String, language: AppLanguage,
         currentOwner: @escaping @MainActor () -> ComposerCommandPresentationOwner?,
         currentVisit: @escaping @MainActor () -> ManualGuideComposerVisit,
         fixture: ManualGuideLauncherNativeFixture? = nil,
         currentDraft: (@MainActor () -> ManualGuideDraftTarget?)? = nil,
         applyDraft: (@MainActor (ComposerCommandPresentationOwner, ManualGuideDraftTarget, String, ManualGuideChatPreviewReceipt) -> Bool)? = nil) {
        if fixture != nil {
            precondition(TestRunDetector.isRunningTests && database.isInMemory && database.dbPath == ":memory:")
        }
        self.visit = visit
        self.database = database
        self.chatTitle = chatTitle
        self.language = language
        self.currentOwner = currentOwner
        self.currentVisit = currentVisit
        self.fixture = fixture
        self.currentDraft = currentDraft
        self.applyDraft = applyDraft
    }

    var body: some View {
        let bar = HStack {
            launchButton
            if opening { ProgressView().controlSize(.small) }
            if unavailable { Text(verbatim: labels.unavailable).font(.caption) }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        return presentSheet(bar)
            .onAppear {
                if mountedVisit == nil { mountedVisit = UUID() }
            }
            .onChange(of: visit) { _, _ in revoke() }
            .onDisappear {
                mountedVisit = nil
                revoke()
            }
    }

    /// - Input: currently rendered mount and local composer observation key.
    /// - Output: the actual launcher Button with optional synthetic observation.
    /// - What: a retained Button closure cannot reopen an obsolete composer mount.
    /// - Dependencies: exact mount nonce and existing open action.
    @ViewBuilder private var launchButton: some View {
        let presented = mountedVisit
        let button = Button(labels.title) { open(presented: presented) }
            .disabled(presented == nil || !visit.eligible || opening)
            .help(labels.description)
            .accessibilityIdentifier("manual.guide.open")
        if let fixture {
            button.buttonStyle(ManualGuideLauncherCaptureStyle(mount: presented, visit: visit, capture: fixture.button))
                .id(ManualGuideLauncherCaptureIdentity(mount: presented, attachment: visit.attachment,
                                                       feed: visit.feed, eligible: visit.eligible))
        } else { button }
    }

    /// - Input: already rendered ordinary launcher content.
    /// - Output: genuine native sheet only in production; same button without a sheet in tests.
    /// - What: the fixture suppresses presentation only, not the open action or validation.
    /// - Dependencies: exact chooser state and optional isolated fixture.
    @ViewBuilder private func presentSheet<V: View>(_ bar: V) -> some View {
        if fixture == nil {
            bar.sheet(item: $chooser, onDismiss: { revoke() }) { selected in
                ManualGuideChooserView(session: selected, currentOwner: currentOwner,
                    canDisplayPrepared: {
                        // A cheap view-state key, not a per-frame SQLite lookup.
                        openedForVisit?.eligible == true && openedForVisit == currentVisit()
                    }, appendPrepared: { previewID in
                        guard openedForVisit?.eligible == true, openedForVisit == currentVisit(),
                              chooser?.id == selected.id, let currentDraft, let applyDraft else { return false }
                        return selected.appendPrepared(previewID: previewID, currentOwner: currentOwner,
                            currentDraft: currentDraft, apply: applyDraft)
                    })
            }
        } else { bar }
    }

    /// - Input: explicit current composer button activation and its rendered mount nonce.
    /// - Output: chooser opened only after its exact local chat proof returns.
    /// - What: no catalog import, draft read/write or provider request.
    /// - Dependencies: live scene owner and bounded off-actor storage witness.
    private func open(presented: UUID?) {
        guard let presented, mountedVisit == presented, visit.eligible, visit == currentVisit(),
              !opening, chooser == nil, let owner = currentOwner(),
              let scope = ManualGuideChatPreviewScope(sessionID: owner.scope.chatID, projectID: owner.scope.projectID,
                projectRoot: owner.scope.projectPath, sessionDirectory: owner.scope.chatDirectory) else { return }
        // The only draft snapshot is this explicit opening; no SQL draft read.
        let target = owner.localVisitID == nil && applyDraft != nil ? currentDraft?() : nil
        guard currentVisit() == visit, currentOwner() == owner else { return }
        fixture?.admitted(presented)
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
            guard !Task.isCancelled, openVisit == token, mountedVisit == presented else { return }
            opening = false
            task = nil
            guard currentVisit() == capturedVisit, currentOwner() == owner else { return }
            guard let receipt, receiptIsCurrent(receipt),
                  let next = ManualGuideChooserSession(owner: owner, receipt: receipt,
                database: database, chatTitle: chatTitle, language: language, draftTarget: target) else {
                unavailable = true
                return
            }
            openedForVisit = capturedVisit
            chooser = next
            fixture?.opened(next)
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

private struct ManualGuideLauncherCaptureIdentity: Hashable {
    let mount: UUID?
    let attachment: UUID?
    let feed: UUID
    let eligible: Bool
}

@MainActor
private struct ManualGuideLauncherCaptureStyle: PrimitiveButtonStyle {
    let mount: UUID?
    let visit: ManualGuideComposerVisit
    let capture: @MainActor (UUID?, ManualGuideComposerVisit, PrimitiveButtonStyleConfiguration) -> Void

    /// - Input: the real launcher primitive configuration and rendered local visit.
    /// - Output: normal Button label with test-only observation.
    /// - What: no alternate action; the fixture triggers the captured production closure.
    /// - Dependencies: SwiftUI primitive style and synthetic observer.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onAppear { capture(mount, visit, configuration) }
            .onChange(of: mount) { _, newMount in capture(newMount, visit, configuration) }
            .onChange(of: visit) { _, newVisit in capture(mount, newVisit, configuration) }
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

    /// - Input: the live primary editable composer.
    /// - Output: exact local draft target or nil on any ineligible visit.
    /// - What: deny unresolved hydration, queued/active and auxiliary presentations.
    /// - Dependencies: current recipient authority, draft epoch and attachments.
    private func manualGuideDraftTarget() -> ManualGuideDraftTarget? {
        guard manualGuideChooserEligible, let owner = composerCommandRecipientOwner(), owner.localVisitID == nil,
              let chat = owner.scope.chatID, let contents = ManualGuideDraftContents(text: messageText,
                files: attachmentStore.attachedFiles, images: attachmentStore.attachedImages) else { return nil }
        return .init(sessionID: chat, revision: draftEditorEpoch, contents: contents)
    }

    /// - Input: admitted chooser owner, exact original draft, literal text and physical receipt.
    /// - Output: true for an accepted owned draft write only.
    /// - What: edit this composer without changing attachments, sending or invoking a provider.
    /// - Dependencies: current draft authority, owned ChatDraftWriter and hydrated baseline.
    private func appendManualGuide(owner: ComposerCommandPresentationOwner, target: ManualGuideDraftTarget,
                                   text: String, receipt: ManualGuideChatPreviewReceipt) -> Bool {
        let writer = appState.environment.drafts
        guard composerCommandRecipientOwner() == owner, receipt.storage == owner.storage,
              writer.hasExplicitDatabaseOwner(appState.databaseBridge.db),
              let current = manualGuideDraftTarget(), target.matches(current) else { return false }
        let snapshot = ChatDraftWriter.makeSnapshot(text: text,
            images: attachmentStore.attachedImages, files: attachmentStore.attachedFiles)
        let sessionID = target.sessionID
        guard writer.saveManualGuide(sessionID: sessionID, snapshot: snapshot, owner: receipt,
            onStatusChange: { @MainActor @Sendable in
                refreshDraftWriteStatus(sessionID: sessionID)
            }) else { return false }
        // SwiftUI's subsequent onChange must not enqueue the same text again
        // through the ordinary, session-ID-only persistence path.
        hydratedDraft = snapshot
        messageText = text
        return true
    }

    var manualGuideChooserEntry: some View {
        ManualGuideComposerLauncher(visit: manualGuideComposerVisit(), database: appState.databaseBridge.db,
            chatTitle: appState.selectedSession?.title ?? "", language: appState.appLanguage,
            currentOwner: {
                guard manualGuideChooserEligible else { return nil }
                return commandPresentationOwner()
            }, currentVisit: { manualGuideComposerVisit() }, currentDraft: { manualGuideDraftTarget() },
            applyDraft: { owner, target, text, receipt in
                appendManualGuide(owner: owner, target: target, text: text, receipt: receipt)
            })
    }
}
