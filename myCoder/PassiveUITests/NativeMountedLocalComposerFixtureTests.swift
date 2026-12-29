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
private final class LocalComposerOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Mounted fixed local composer commands", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                 && ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_COMPOSER_FIXTURE"] == "1"
                 && AppLog.scopedTestLogDestination != nil))
struct NativeMountedLocalComposerFixtureTests {
    @Test("Actual /plan, direct model draft and no-project /context do not submit a model")
    func actualLocalComposerOnly() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let defaults = TestDefaults("mounted-local-composer-fixture")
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
        // Only the two UUID-named direct descendants of the test temp root
        // can ever be cleaned up by this fixture.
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
        try #require(state.selectedWorkspace == nil && state.selectedProviderID.isEmpty
            && state.selectedModel.isEmpty && !state.serverConnected
            && environment.drafts.hasExplicitDatabaseOwner(db))
        let id = "local-composer-\(UUID().uuidString)"
        let chat = ChatSession(id: id, title: "Synthetic local command chat", directory: "")
        try db.insertSession(id: id, projectId: ChatSession.standaloneProjectKey, title: chat.title, directory: "")
        state.sessions = [chat]
        state.selectedSession = chat
        try #require(SessionContextLoader.gitDirectoryPath(workspacePath: nil, sessionDirectory: "") == nil)
        // This narrower mount installs the actual composer state and native
        // attachment, not the full feed or its global keyboard/model observers.
        // Do not claim an ordinary visible chat or Settings window ingress.
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = id
        let fixture = MountedLocalComposerFixture(state: state, bridge: bridge, defaults: defaults, sessionID: id)
        var panel = ChatPanelView(messageStore: store) { _ in }
        panel.mountedLocalComposerFixture = fixture
        let sceneID = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: sceneID)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: sceneID, bridge: bridge,
            initial: state.workspaceSceneBackendSelection)
        let view = panel
            .environment(visibility)
            .environment(selection)
            .environment(\.passiveTextPoolOwnerID, sceneID)
            .environmentObject(state)
            .environment(environment)
            .environment(state.uiServices)
            .defaultAppStorage(defaults)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
                           y: (screens.map(\.minY).min() ?? 0) - 1200, width: 880, height: 570)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = LocalComposerOffscreenWindow(contentRect: frame, styleMask: [.borderless],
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
        try #require(fixture.isReady && visibility.livePresentationID != nil,
                     "No installed synthetic composer with exact native attachment")
        let receipt = try #require(fixture.runOnce())
        let argument = MountedLocalComposerFixture.argument
        #expect(receipt.modeBefore == AgentMode.build.rawValue)
        #expect(receipt.modeAfter == AgentMode.plan.rawValue)
        #expect(receipt.afterPlan.text == argument)
        #expect(receipt.afterDraftInsertion.text == "/fix \n" + argument)
        #expect(receipt.beforePlan.fileNames == ["fixture.swift"])
        #expect(receipt.beforePlan.fileIDs.count == 1 && receipt.beforePlan.imageIDs.count == 1)
        #expect(receipt.afterPlan.fileIDs == receipt.beforePlan.fileIDs)
        #expect(receipt.afterDraftInsertion.fileIDs == receipt.beforePlan.fileIDs)
        #expect(receipt.afterPlan.imageIDs == receipt.beforePlan.imageIDs)
        #expect(receipt.afterDraftInsertion.imageIDs == receipt.beforePlan.imageIDs)
        #expect(receipt.afterDraftInsertion.imagePayloads == receipt.beforePlan.imagePayloads)
        #expect(receipt.rowsBefore == receipt.rowsAfterDraft)
        try #require(receipt.contextRequested)
        for _ in 0..<120 {
            if store.messages.count > receipt.rowsBefore.count { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        let context = try #require(store.messages.last)
        #expect(store.messages.count == receipt.rowsBefore.count + 1)
        #expect(context.role == .assistant)
        #expect(context.content.contains("Git: no repository"))
        #expect(context.content.contains("Agent mode:") && context.content.contains("plan"))
        #expect(context.content.contains("fixture.swift"))
        #expect(state.pendingGitAction == nil)
        #expect(environment.drafts.hasExplicitDatabaseOwner(db))
        #expect(state.gitRepositoryPath == nil)
        #expect(!state.isLoading && !state.isCompilingContext && !window.isKeyWindow)
        #expect(NSApp.keyWindow === previousKey)
    }
}
#endif
