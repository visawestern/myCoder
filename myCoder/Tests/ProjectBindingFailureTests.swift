import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Project binding does not publish workspace changes after a database failure")
struct ProjectBindingFailureTests {
    @Test("A stopped database keeps the chat, workspace list and selection key",
          arguments: [false, true])
    func failedBindingKeepsVisibleState(alreadyListed: Bool) {
        let db = DatabaseManager(inMemory: true)
        let bridge = DatabaseBridge(db: db)
        let defaults = TestDefaults("binding-failure")
        let state = AppState(defaults: defaults, databaseBridge: bridge)
        let standalone = ChatSession.standaloneProjectKey
        let original = Workspace(id: standalone, name: "Chats", path: standalone)
        let target = Workspace(id: "/fixture-storage-target", name: "Target", path: "/fixture-storage-target")
        let session = ChatSession(id: "fixture-chat", directory: standalone)
        state.workspaces = alreadyListed ? [original, target] : [original]
        state.selectedWorkspace = original
        state.sessions = [session]
        state.selectedSession = session
        defaults.set(original.id, forKey: "com.mycoder.lastWorkspaceID")
        db.db = nil

        let result = state.bindSessionToProject(sessionID: session.id, path: target.path)
        let ids = state.workspaces.map(\.id)
        let expected = alreadyListed ? [original.id, target.id] : [original.id]
        let directory = state.sessions.first?.directory
        let selectedDirectory = state.selectedSession?.directory
        let selectedWorkspace = state.selectedWorkspace?.id
        let persistedSelection = defaults.string(forKey: "com.mycoder.lastWorkspaceID")
        #expect(result == nil)
        #expect(ids == expected)
        #expect(directory == standalone)
        #expect(selectedDirectory == standalone)
        #expect(selectedWorkspace == original.id)
        #expect(persistedSelection == original.id)
    }
}
