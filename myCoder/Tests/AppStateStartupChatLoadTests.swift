import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Workspace restoration loads the chat list once",
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_A02"] == "1"))
struct AppStateStartupChatLoadTests {
    enum RestoreMode: CaseIterable, Sendable {
        case project
        case emptyProject
        case standalone
        case missingProject

        var hasProject: Bool { self == .project || self == .emptyProject }
    }

    @Test("Startup and sidebar mount share one project read; foreign and stale lists stay separate",
          arguments: RestoreMode.allCases)
    func loadsOneOwnedList(mode: RestoreMode) async throws {
        try NativeMountedQATestHost.requireIsolated()
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("startup-chat-\(UUID())", isDirectory: true)
        let path = scratch.appendingPathComponent("owner").path
        let otherPath = scratch.appendingPathComponent("other").path
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: scratch)
        bridge.upsertProject(id: "owner", name: "Owner", path: path, gitRemote: nil, gitBranch: nil)
        bridge.upsertProject(id: "other", name: "Other", path: otherPath, gitRemote: nil, gitBranch: nil)
        if mode != .emptyProject {
            bridge.createSession(id: "own", projectId: path, title: "Own", directory: path)
            try bridge.db.insertSession(id: "child", projectId: ChatSession.normalizedPath(path),
                                        title: "Nested row", directory: path, parentSessionId: "own")
            try bridge.db.insertSession(id: "orphan", projectId: ChatSession.normalizedPath(path),
                                        title: "No visible parent", directory: path, parentSessionId: "missing")
            try bridge.db.insertSession(id: "empty-parent", projectId: ChatSession.normalizedPath(path),
                                        title: "Existing sidebar root", directory: path, parentSessionId: "")
        }
        bridge.createSession(id: "other", projectId: otherPath, title: "Other", directory: otherPath)
        let standalone = ChatSession.standaloneProjectKey
        bridge.createSession(id: "solo", projectId: standalone, title: "Solo", directory: standalone)

        let defaults = TestDefaults("startup-chat-load")
        defer { defaults.removeDomain() }
        let scope = WorkspaceWindowPersistenceScope.scene(UUID())
        let restoredID: String
        switch mode {
        case .project, .emptyProject: restoredID = "owner"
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

        if mode.hasProject {
            let workspace = try #require(state.selectedWorkspace)
            // This is the same entry point the sidebar row calls on mount:
            // await any duplicate explicitly so timing cannot hide the read.
            let sidebarLoad = state.loadSidebarSessions(for: workspace)
            await sidebarLoad?.value
            let queuedMountRead = sidebarLoad != nil
            #expect(!queuedMountRead)
            let projectRows = mode == .project ? ["own"] : []
            let sidebarRows = mode == .project ? Set(["own", "empty-parent"]) : []
            #expect(Set(state.sidebarProjectSessions["owner"]?.map(\.id) ?? []) == sidebarRows)
            #expect(state.workspaces.first { $0.id == "owner" }?.tasks.map(\.id) == projectRows)
            let children = try #require(state.sidebar.projectChildrenByPath[workspace.path])
            if mode == .project {
                #expect(children["own"]?.map(\.id) == ["child"])
                #expect(children["missing"]?.map(\.id) == ["orphan"])
            } else {
                #expect(children.isEmpty)
            }
        }
        let counts = trace.reads
        #expect(counts.project == (mode.hasProject ? 1 : 0))
        #expect(counts.standalone == 1)
        #expect(state.sessions.map(\.id) == (mode == .project ? ["own", "solo"] : ["solo"]))
        #expect(state.sidebarProjectlessSessions.map(\.id) == ["solo"])
        #expect(state.selectedWorkspace?.id == (mode == .missingProject ? nil : restoredID))

        if mode == .project {
            let owner = try #require(state.selectedWorkspace)
            let other = try #require(state.workspaces.first { $0.id == "other" })
            // Remove only the fixture's in-memory table from the read path.
            // No successful (including empty) project cache may be changed.
            let cachedRoots = state.sidebarProjectSessions[owner.id]?.map(\.id)
            let cachedChildren = state.sidebar.projectChildrenByPath[owner.path]?.mapValues { $0.map(\.id) }
            try connection.run("ALTER TABLE sessions RENAME TO unavailable_sessions")
            await state.loadSessionsFromDatabase(projectId: owner.id, seedSidebarTree: true)
            let failedRefresh = try #require(state.loadSidebarSessions(for: owner, force: true))
            await failedRefresh.value
            #expect(state.sessions.map(\.id) == ["own", "solo"])
            #expect(state.sidebarProjectSessions[owner.id]?.map(\.id) == cachedRoots)
            #expect(state.sidebar.projectChildrenByPath[owner.path]?.mapValues { $0.map(\.id) } == cachedChildren)
            #expect(state.workspaces.first { $0.id == owner.id }?.tasks.map(\.id) == ["own"])
            state.selectWorkspace(other, reloadSessions: false)
            await state.loadSessionsFromDatabase(projectId: other.id, seedSidebarTree: true)
            #expect(state.sessions.map(\.id) == ["solo"])
            let failedMount = try #require(state.loadSidebarSessions(for: other))
            await failedMount.value
            #expect(state.sidebarProjectSessions[other.id] == nil)
            #expect(state.sidebar.projectChildrenByPath[other.path] == nil)
            try connection.run("ALTER TABLE unavailable_sessions RENAME TO sessions")
            let successfulRetry = try #require(state.loadSidebarSessions(for: other))
            await successfulRetry.value
            #expect(state.sidebarProjectSessions[other.id]?.map(\.id) == ["other"])
            state.selectWorkspace(owner, reloadSessions: false)
            await verifyStaleVisitCannotReload(state, from: owner, via: other, trace: trace)
        }
    }

    private func verifyStaleVisitCannotReload(_ state: AppState, from owner: Workspace,
                                              via other: Workspace, trace: SessionReadTrace) async {
        let oldVisit = state.tabs.workspaceSelectionGeneration
        state.selectWorkspace(other, reloadSessions: false)
        await state.loadSessionsFromDatabase(projectId: other.id)
        let otherReads = trace.reads
        await state.loadSessionsFromDatabase(projectId: owner.id, selectionGeneration: oldVisit)
        #expect(state.sessions.map(\.id) == ["other", "solo"])
        #expect(trace.reads.project == otherReads.project)
        #expect(trace.reads.standalone == otherReads.standalone)

        state.selectWorkspace(owner, reloadSessions: false)
        await state.loadSessionsFromDatabase(projectId: owner.id)
        let freshOwnerReads = trace.reads
        await state.loadSessionsFromDatabase(projectId: owner.id, selectionGeneration: oldVisit)
        #expect(state.sessions.map(\.id) == ["own", "solo"])
        #expect(trace.reads.project == freshOwnerReads.project)
        #expect(trace.reads.standalone == freshOwnerReads.standalone)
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
