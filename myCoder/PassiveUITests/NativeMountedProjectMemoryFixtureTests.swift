#if DEBUG
import AppKit
import SwiftUI
import Testing
import SQLite
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class MemoryComposerOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Mounted explicit project memory command", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                 && ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_COMPOSER_FIXTURE"] == "1"
                 && AppLog.scopedTestLogDestination != nil))
struct NativeMountedProjectMemoryFixtureTests {
    @Test("Only the exact synthetic project and chat receive the explicit nonempty memory",
          arguments: [false, true])
    func actualRemember(nonempty: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let defaults = TestDefaults("mounted-project-memory-fixture")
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
        let root = MountedLocalComposerFixture.memoryProjectRoot(in: home)
        let foreignRoot = ChatSession.normalizedPath(home.appendingPathComponent("synthetic-memory-other").path)
        try #require(!FileManager.default.fileExists(atPath: root)
            && !FileManager.default.fileExists(atPath: foreignRoot))
        let own = Workspace(id: root, name: "Synthetic memory owner", path: root)
        let foreign = Workspace(id: foreignRoot, name: "Synthetic other project", path: foreignRoot)
        let chat = ChatSession(id: "memory-own-\(UUID().uuidString)", title: "Own memory chat", directory: root)
        let other = ChatSession(id: "memory-other-\(UUID().uuidString)", title: "Other memory chat", directory: foreignRoot)
        try db.insertProject(id: own.id, name: own.name, path: own.path)
        try db.insertProject(id: foreign.id, name: foreign.name, path: foreign.path)
        try db.insertSession(id: chat.id, projectId: own.id, title: chat.title, directory: chat.directory)
        try db.insertSession(id: other.id, projectId: foreign.id, title: other.title, directory: other.directory)
        let connection = try #require(db.db)
        let ownPrefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
        let foreignPrefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: foreignRoot)
        try #require(ownPrefix != foreignPrefix)
        try ProjectMemoryStore.createSchema(connection, prefix: foreignPrefix)
        let foreignStore = ProjectMemoryStore(db: connection, prefix: foreignPrefix)
        let sentinel = ProjectMemoryChunk(id: "foreign-sentinel", projectID: foreignRoot, kind: "fact",
            text: "Other synthetic note", files: [], tags: [], createdAt: 1, updatedAt: 1)
        try foreignStore.upsert(sentinel)
        // Direct record setters do not call activateWorkspace/openHistory/Git.
        // The fixed minimal mount also omits those ordinary observers.
        state.workspaces = [own, foreign]
        state.sessions = [chat, other]
        state.selectedWorkspace = own
        state.selectedSession = chat
        try #require(state.projectFileIndexWatcher == nil
            && state.gitRepositoryPath == nil && !state.isLoading)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        let fixture = MountedLocalComposerFixture(state: state, bridge: bridge, defaults: defaults,
            sessionID: chat.id, scenario: .projectMemory(nonempty: nonempty))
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
        let window = MemoryComposerOffscreenWindow(contentRect: frame, styleMask: [.borderless],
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
        let receipt = try #require(fixture.runMemoryOnce())
        #expect(receipt.submitted == (nonempty ? "/remember " + MountedLocalComposerFixture.memoryArgument : "/remember"))
        #expect(receipt.retainedDraft.isEmpty && receipt.priorRows.isEmpty)
        if nonempty {
            for _ in 0..<120 {
                if !store.messages.isEmpty { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let response = try #require(store.messages.last)
            #expect(store.messages.count == 1 && response.role == .assistant)
            #expect(response.content.contains(MountedLocalComposerFixture.memoryArgument))
            let memory = try ProjectMemoryStore(db: connection, prefix: ownPrefix).all()
            #expect(memory.count == 1 && memory.first?.projectID == root
                && memory.first?.text == MountedLocalComposerFixture.memoryArgument)
            let saved = try db.getMessagesBySession(sessionId: chat.id)
            #expect(saved.count == 1 && saved.first?.id == response.id)
        } else {
            for _ in 0..<120 {
                if state.shellActionNotice != nil { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            #expect(state.shellActionNotice == L.t(.locMemoryUsage))
            #expect(store.messages.isEmpty)
            let tables = try connection.scalar(
                "SELECT count(*) FROM sqlite_master WHERE type = 'table' AND name = ? COLLATE BINARY",
                ownPrefix + "_memory_chunks") as? Int64
            #expect(tables == 0)
            #expect(try db.getMessagesBySession(sessionId: chat.id).isEmpty)
        }
        #expect(try foreignStore.all() == [sentinel])
        #expect(try db.getMessagesBySession(sessionId: other.id).isEmpty)
        #expect(state.pendingGitAction == nil && state.gitRepositoryPath == nil)
        #expect(!state.serverConnected && !state.isLoading && !state.isCompilingContext
            && NSApp.keyWindow === previousKey)
    }
}
#endif
