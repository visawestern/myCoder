#if DEBUG
import AppKit
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class ModelDraftComposerOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Mounted model command hints and direct draft retention", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                 && ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_COMPOSER_FIXTURE"] == "1"
                 && AppLog.scopedTestLogDestination != nil))
struct NativeMountedModelCommandDraftTests {
    @Test("Five targetless model hints and enabled custom insertions preserve drafts and attachments")
    func actualHintsAndDrafts() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let defaults = TestDefaults("mounted-model-command-drafts")
        defer { defaults.removeDomain() }
        let previousCommandHistory = SlashCommandRegistry.usageHistory()
        defer {
            SlashCommandRegistry.resetHistory()
            for name in previousCommandHistory.reversed() { SlashCommandRegistry.recordUsage(name: name) }
        }
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-local-composer-fixture-\(UUID().uuidString)")
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db))
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment,
                             uiServices: uiServices)
        let temporaryRoot = FileManager.default.temporaryDirectory.standardizedFileURL
        let registry = state.registryHomeDirectory
        try #require(home.lastPathComponent.hasPrefix("mycoder-local-composer-fixture-")
            && home.deletingLastPathComponent().standardizedFileURL == temporaryRoot
            && registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == temporaryRoot)
        defer {
            for directory in [home, registry] where FileManager.default.fileExists(atPath: directory.path) {
                do { try FileManager.default.removeItem(at: directory) } catch { Issue.record(error) }
            }
        }
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings {
            $0.indexRepositories = false
            $0.indexNewFolders = false
        }
        state.setLanguage(.english)
        try #require(state.selectedWorkspace == nil && state.selectedProviderID.isEmpty
            && state.selectedModel.isEmpty && !state.serverConnected
            && environment.drafts.hasExplicitDatabaseOwner(db))
        let id = "model-draft-\(UUID().uuidString)"
        let chat = ChatSession(id: id, title: "Synthetic model command drafts", directory: "")
        try db.insertSession(id: id, projectId: ChatSession.standaloneProjectKey, title: chat.title, directory: "")
        state.sessions = [chat]
        state.selectedSession = chat
        try #require(SessionContextLoader.gitDirectoryPath(workspacePath: nil, sessionDirectory: "") == nil)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = id
        let fixture = MountedLocalComposerFixture(state: state, bridge: bridge, defaults: defaults,
                                                   sessionID: id, scenario: .modelDrafts)
        let completed = Task<Void, Never> {}
        await completed.value
        fixture.completedTaskForEnvelope = completed
        var panel = ChatPanelView(messageStore: store) { _ in }
        panel.mountedLocalComposerFixture = fixture
        let sceneID = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: sceneID)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge,
            initial: state.workspaceSceneBackendSelection)
        let view = panel.environment(visibility).environment(selection)
            .environment(\.passiveTextPoolOwnerID, sceneID).environmentObject(state)
            .environment(environment).environment(state.uiServices).defaultAppStorage(defaults)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection,
                    admissionRegistry: state.workspaceSceneActionAdmission, stateOwner: state)
                    .frame(width: 0, height: 0).allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
            y: (screens.map(\.minY).min() ?? 0) - 1200, width: 880, height: 570)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = ModelDraftComposerOffscreenWindow(contentRect: frame, styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            fixture.clear()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        try #require(!window.canBecomeKey && !window.canBecomeMain && !window.isKeyWindow
            && !window.isMainWindow && window.alphaValue == 0 && NSApp.keyWindow === previousKey
            && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        for _ in 0..<120 {
            if fixture.isReady { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(fixture.isReady && visibility.livePresentationID != nil)
        let mounted = try #require(state.workspaceSceneActionAdmission.activeBackendSceneAttachment(for: window, state: state))
        #expect(mounted.sceneID == sceneID && mounted.attachmentID == visibility.livePresentationID)
        #expect(!window.isKeyWindow && NSApp.keyWindow === previousKey)
        let receipt = try #require(fixture.runModelDraftsOnce())
        let expected = ["explain", "fix", "refactor", "document", "debug"]
        #expect(receipt.hints.map(\.command) == expected)
        #expect(receipt.insertions.map(\.command) == expected)
        #expect(receipt.rowsBefore.isEmpty && receipt.rowsAfter == receipt.rowsBefore && store.messages.isEmpty)
        for hint in receipt.hints {
            #expect(hint.actual == hint.expected && !hint.expected.isEmpty)
            #expect(hint.retained.text == "/" + hint.command)
            #expect(hint.retained.fileIDs.isEmpty && hint.retained.imageIDs.isEmpty)
        }
        for insertion in receipt.insertions {
            #expect(insertion.before.text == MountedLocalComposerFixture.retainedModelDraft)
            #expect(insertion.after.text == "/" + insertion.command + " \n" + insertion.before.text)
            #expect(insertion.before.fileNames == ["fixture.swift"])
            #expect(insertion.before.fileIDs.count == 1 && insertion.before.imageIDs.count == 1)
            #expect(insertion.after.fileNames == insertion.before.fileNames)
            #expect(insertion.after.fileIDs == insertion.before.fileIDs)
            #expect(insertion.after.imageIDs == insertion.before.imageIDs)
            #expect(insertion.after.imagePayloads == insertion.before.imagePayloads)
        }
        let custom = receipt.custom
        #expect(custom.name == "describe-topic" && custom.templateRemainedAbsent)
        #expect(!custom.disabledOffered && custom.afterDisabled == custom.before)
        #expect(!custom.collisionOffered && custom.afterCollision == custom.before)
        #expect(!custom.staleOffered && custom.afterStale == custom.before)
        #expect(custom.rejectedBefore.text == "/describe-topic exact  retained argument\nnext line ")
        #expect(custom.rejectedAfter == custom.rejectedBefore)
        #expect(custom.rejectionNotice == "Command not found: /describe-topic")
        #expect(custom.before.text == MountedLocalComposerFixture.retainedModelDraft)
        #expect(custom.afterEnabled.text == "/describe-topic \n" + custom.before.text)
        #expect(custom.before.fileNames == ["fixture.swift"])
        #expect(custom.before.fileIDs.count == 1 && custom.before.imageIDs.count == 1)
        #expect(custom.afterEnabled.fileNames == custom.before.fileNames)
        #expect(custom.afterEnabled.fileIDs == custom.before.fileIDs)
        #expect(custom.afterEnabled.imageIDs == custom.before.imageIDs)
        #expect(custom.afterEnabled.imagePayloads == custom.before.imagePayloads)
        let envelope = receipt.envelope
        #expect(Set(envelope.denied.keys) == ["foreign-scene", "retired-attachment", "foreign-visit",
            "foreign-bridge", "foreign-storage", "foreign-environment", "compiling", "local-reservation",
            "unrelated-reservation-does-not-block", "sibling-reservation", "stale-draft", "stale-feed", "backend-ABA", "non-key-callback"])
        #expect(envelope.completedTaskAllowed)
        #expect(envelope.initialResolvedTypingAllowed)
        #expect(envelope.denied.values.allSatisfy { $0 })
        #expect(envelope.before.text == "Retained synthetic envelope draft")
        #expect(envelope.afterRejected == envelope.before)
        #expect(envelope.afterAccepted.text == "/explain \n" + envelope.before.text)
        #expect(envelope.afterAccepted.fileIDs == envelope.before.fileIDs
            && envelope.afterAccepted.fileNames == envelope.before.fileNames
            && envelope.afterAccepted.imageIDs == envelope.before.imageIDs
            && envelope.afterAccepted.imagePayloads == envelope.before.imagePayloads)
        let hydration = envelope.pendingHydration
        #expect(hydration.deniedWhileReading && hydration.staleCompletionPreserved)
        #expect(hydration.staleSameVisitEditorDenied)
        let completedHydration = await hydration.finish()
        let restored = try #require(completedHydration)
        #expect(restored.staleReadDenied && restored.staleResolvedEditorDenied && restored.failedReadDenied)
        #expect(restored.attachmentsOnlyRetained && restored.explicitEditorUnlocked)
        #expect(restored.resolvedEditorTypingRetained && restored.staleStorageEditorDenied)
        #expect(restored.restored.text == "Existing saved synthetic draft")
        #expect(restored.restored.fileNames == hydration.expectedFileNames
            && restored.restored.imagePayloads == hydration.expectedImagePayloads)
        #expect(restored.afterInsertion.text == "/explain \n" + restored.restored.text)
        #expect(restored.afterInsertion.fileIDs == restored.restored.fileIDs
            && restored.afterInsertion.imageIDs == restored.restored.imageIDs
            && restored.afterInsertion.imagePayloads == restored.restored.imagePayloads)
        #expect(try db.getMessagesBySession(sessionId: id).isEmpty)
        #expect(!state.serverConnected && !state.isLoading && !state.isCompilingContext
            && state.pendingGitAction == nil && state.gitRepositoryPath == nil
            && NSApp.keyWindow === previousKey)
    }

    /// A retained native editor must publish through the newly presented
    /// binding, not its creation-time hydration/scene callback.
    @Test("Retained ZeroInset editor adopts its fresh binding without a key window")
    func nativeEditorRefreshesBinding() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousKey = NSApp.keyWindow
        @MainActor final class Sink {
            var value = "Synthetic initial editor"
            var binding: Binding<String> { Binding(get: { self.value }, set: { self.value = $0 }) }
        }
        let old = Sink()
        let fresh = Sink()
        let host = NSHostingView(rootView: ZeroInsetTextField(text: old.binding,
            placeholder: "Initial synthetic placeholder", multiline: true))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 80)
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
        host.layoutSubtreeIfNeeded()
        func editors(in view: NSView) -> [ZeroInsetTextView] {
            ((view as? ZeroInsetTextView).map { [$0] } ?? [])
                + view.subviews.flatMap { editors(in: $0) }
        }
        let firstEditors = editors(in: host)
        try #require(firstEditors.count == 1)
        let editor = try #require(firstEditors.first)
        let coordinator = try #require(editor.delegate as? ZeroInsetTextField.Coordinator)
        #expect(editor.placeholderString == "Initial synthetic placeholder")
        host.rootView = ZeroInsetTextField(text: fresh.binding,
            placeholder: "Current synthetic placeholder", multiline: true)
        for _ in 0..<120 {
            host.layoutSubtreeIfNeeded()
            if editor.placeholderString == "Current synthetic placeholder" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let currentEditors = editors(in: host)
        try #require(currentEditors.count == 1 && currentEditors.first === editor
            && editor.delegate === coordinator && editor.placeholderString == "Current synthetic placeholder")
        try #require(host.window == nil && editor.window == nil && NSApp.keyWindow === previousKey)
        editor.string = "Fresh synthetic editor input"
        coordinator.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
        #expect(old.value == "Synthetic initial editor")
        #expect(fresh.value == "Fresh synthetic editor input")
        #expect(host.window == nil && NSApp.keyWindow === previousKey)
    }
}
#endif
