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
private final class ContextComposerOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Mounted read-only project context command", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                 && ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_COMPOSER_FIXTURE"] == "1"
                 && AppLog.scopedTestLogDestination != nil))
struct NativeMountedProjectContextFixtureTests {
    @Test("Actual /context shows synthetic project metadata and denies delayed A-B-A result",
          arguments: [false, true])
    func actualProjectContext(stale: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let defaults = TestDefaults("mounted-project-context-fixture")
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
        try #require(state.selectedWorkspace == nil && state.selectedProviderID.isEmpty
            && state.selectedModel.isEmpty && !state.serverConnected
            && environment.drafts.hasExplicitDatabaseOwner(db))
        let source = MountedProjectContextSnapshotFixture(namespace: home, delayed: stale)
        let root = MountedProjectContextSnapshotFixture.projectRoot(in: home)
        try #require(!FileManager.default.fileExists(atPath: root))
        let workspace = Workspace(id: root, name: "Synthetic context owner", path: root)
        let chat = ChatSession(id: "context-own-\(UUID().uuidString)", title: "Own context chat", directory: root)
        let other = ChatSession(id: "context-other-\(UUID().uuidString)", title: "Other context chat", directory: root)
        try db.insertProject(id: workspace.id, name: workspace.name, path: workspace.path)
        try db.insertSession(id: chat.id, projectId: workspace.id, title: chat.title, directory: chat.directory)
        try db.insertSession(id: other.id, projectId: workspace.id, title: other.title, directory: other.directory)
        try db.insertMessage(id: "foreign-sentinel", sessionId: other.id, role: "user", content: "Other synthetic row")
        // Fixed direct test records; no actual provider inventory/route or Git refresh.
        state.workspaces = [workspace]
        state.sessions = [chat, other]
        state.selectedWorkspace = workspace
        state.selectedSession = chat
        state.selectedProviderID = MountedProjectContextSnapshotFixture.providerID
        state.selectedModel = MountedProjectContextSnapshotFixture.modelID
        state.agentMode = .plan
        state.setLanguage(.english)
        try #require(state.projectFileIndexWatcher == nil && state.gitRepositoryPath == nil
            && !state.serverConnected && !state.isLoading)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        let fixture = MountedLocalComposerFixture(state: state, bridge: bridge, defaults: defaults,
            sessionID: chat.id, scenario: .projectContext(source))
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
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection)
                    .frame(width: 0, height: 0).allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
            y: (screens.map(\.minY).min() ?? 0) - 1200, width: 880, height: 570)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = ContextComposerOffscreenWindow(contentRect: frame, styleMask: [.borderless],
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
        let receipt = try #require(fixture.runProjectContextOnce())
        #expect(receipt.before.text == "/context" && receipt.after.text.isEmpty)
        #expect(receipt.before.fileNames == ["fixture.swift"] && receipt.before.fileIDs.count == 1)
        #expect(receipt.before.imageIDs.count == 1 && receipt.before.imagePayloads.count == 1)
        #expect(receipt.after.fileIDs == receipt.before.fileIDs && receipt.after.fileNames == receipt.before.fileNames)
        #expect(receipt.after.imageIDs == receipt.before.imageIDs && receipt.after.imagePayloads == receipt.before.imagePayloads)
        #expect(receipt.priorRows.isEmpty)
        if stale {
            for _ in 0..<120 {
                if source.isWaiting { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(source.isWaiting && source.reads == 1 && source.readPath == root)
            let priorVisit = state.workspaceSceneBackendVisit
            let feedVisit = store.partsHydrationVisitID
            state.selectedSession = other
            store.currentSessionID = other.id
            state.selectedSession = chat
            store.currentSessionID = chat.id
            #expect(state.workspaceSceneBackendVisit != priorVisit && store.partsHydrationVisitID != feedVisit)
            source.releaseRead()
        }
        for _ in 0..<120 {
            if source.completedDispatches == 1 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(source.completedDispatches == 1 && source.reads == 1 && source.readPath == root)
        if stale {
            #expect(store.messages.isEmpty && state.gitRepositoryPath == nil && state.vcsChanges.isEmpty)
            #expect(try db.getMessagesBySession(sessionId: chat.id).isEmpty)
        } else {
            let message = try #require(store.messages.last)
            #expect(store.messages.count == 1 && message.role == .assistant)
            let expected = [
                "🧭 **Context**", "• Workspace: `" + root + "`", "• Agent mode: `plan`",
                "• Model: `" + MountedProjectContextSnapshotFixture.modelID + "`",
                "• Provider: `" + MountedProjectContextSnapshotFixture.providerID + "`",
                "• Git branch: `" + MountedProjectContextSnapshotFixture.branch + "`",
                "• Git remote: configured", "• Changed files: 2", "• Test runner: `swift test`", "• fixture.swift"
            ].joined(separator: "\n")
            #expect(message.content == expected)
            let saved = try db.getMessagesBySession(sessionId: chat.id)
            #expect(saved.count == 1 && saved.first?.id == message.id && saved.first?.content == expected)
            #expect(state.gitRepositoryPath == root && state.gitBranch == MountedProjectContextSnapshotFixture.branch)
            #expect(state.vcsChanges.count == 2 && state.sessionGitTotals.additions == 5 && state.sessionGitTotals.deletions == 1)
            #expect(state.hasBoundGitRepository)
        }
        let foreign = try db.getMessagesBySession(sessionId: other.id)
        #expect(foreign.count == 1 && foreign.first?.id == "foreign-sentinel" && foreign.first?.content == "Other synthetic row")
        #expect(!FileManager.default.fileExists(atPath: root) && state.pendingGitAction == nil)
        #expect(!state.serverConnected && !state.isLoading && !state.isCompilingContext
            && NSApp.keyWindow === previousKey && window.alphaValue == 0 && !window.isKeyWindow)
    }
}
#endif
