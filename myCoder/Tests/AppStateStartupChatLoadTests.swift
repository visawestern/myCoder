import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Workspace restoration loads the chat list once")
struct AppStateStartupChatLoadTests {
    enum RestoreMode: CaseIterable, Sendable {
        case project
        case standalone
        case missingProject
    }

    @Test("Startup reads its own project rows once and preserves projectless chats",
          arguments: RestoreMode.allCases)
    func loadsOneOwnedList(mode: RestoreMode) async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-chat-\(UUID())", isDirectory: true)
        let path = scratch.appendingPathComponent("owner").path
        let otherPath = scratch.appendingPathComponent("other").path
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: scratch)
        bridge.upsertProject(id: "owner", name: "Owner", path: path, gitRemote: nil, gitBranch: nil)
        bridge.createSession(id: "own", projectId: path, title: "Own", directory: path)
        bridge.createSession(id: "other", projectId: otherPath, title: "Other", directory: otherPath)
        let standalone = ChatSession.standaloneProjectKey
        bridge.createSession(id: "solo", projectId: standalone, title: "Solo", directory: standalone)

        let defaults = TestDefaults("startup-chat-load")
        defer { defaults.removeDomain() }
        let scope = WorkspaceWindowPersistenceScope.scene(UUID())
        let restoredID: String
        switch mode {
        case .project: restoredID = "owner"
        case .standalone: restoredID = standalone
        case .missingProject: restoredID = "missing"
        }
        defaults.set(restoredID, forKey: scope.key(.lastWorkspaceID))
        let state = AppState(defaults: defaults, databaseBridge: bridge, windowPersistence: scope)
        state.updateSettings { $0.indexRepositories = false }

        let connection = try #require(bridge.db.db)
        let trace = SessionReadTrace()
        connection.trace(trace.count)
        defer { connection.trace(nil) }

        await state.initializeDatabase()
        // Also give a mistakenly queued selection refresh a chance to run.
        // The old startup path already fails the standalone-read check synchronously.
        for _ in 0..<4 { await Task.yield() }

        let counts = trace.reads
        #expect(counts.project == (mode == .project ? 1 : 0))
        #expect(counts.standalone == 1)
        #expect(state.sessions.map(\.id) == (mode == .project ? ["own", "solo"] : ["solo"]))
        #expect(state.sidebarProjectlessSessions.map(\.id) == ["solo"])
        #expect(state.selectedWorkspace?.id == (mode == .missingProject ? nil : restoredID))
        if mode == .project {
            #expect(state.sidebarProjectSessions["owner"]?.map(\.id) == ["own"])
            #expect(state.workspaces.first { $0.id == "owner" }?.tasks.map(\.id) == ["own"])
        }
    }

    /// Counts actually executed SQLite statements on the fixture's private connection.
    private final class SessionReadTrace {
        private let lock = NSLock()
        private var project = 0
        private var standalone = 0

        var reads: (project: Int, standalone: Int) {
            lock.lock()
            defer { lock.unlock() }
            return (project, standalone)
        }

        func count(_ sql: String) {
            let query = sql.lowercased()
            guard query.hasPrefix("select "), query.contains("from \"sessions\""),
                  query.contains("order by "), query.contains("\"updated_at\"") else { return }
            lock.lock()
            defer { lock.unlock() }
            if query.contains(" where "), query.contains("\"project_id\"") {
                project += 1
            } else if !query.contains(" where ") {
                standalone += 1
            }
        }
    }
}
