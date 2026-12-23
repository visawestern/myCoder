import Foundation
import SQLite
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ordinary function-level tests: the same read/projection used by AppState,
/// on a private SQLite connection. No AppState, settings, watchers, window or
/// operating-system account fixture is initialized.
@Suite("Local chat-list read without an application profile")
struct WorkspaceChatListReadTests {
    @Test("Project read obtains project rows and standalone rows exactly once",
          arguments: [true, false])
    func projectReadUsesSharedSQL(seedTree: Bool) throws {
        let fixture = try Fixture()
        let connection = try #require(fixture.bridge.db.db)
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }

        let visit = UUID()
        let target = try #require(WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: fixture.owner, workspaces: fixture.workspaces
        ))
        let result = WorkspaceChatListRead.load(
            projectID: target, selectionGeneration: visit, currentVisit: visit,
            selectedWorkspace: fixture.owner, workspaces: fixture.workspaces,
            seedSidebarTree: seedTree, database: fixture.bridge
        )
        guard case let .project(owner, roots, sidebarTree, standalone) = result else {
            Issue.record("Expected a project projection")
            return
        }
        #expect(owner == fixture.owner)
        #expect(roots.map(\.id) == ["own"])
        #expect((roots + standalone).map(\.id) == ["own", "solo"])
        #expect(standalone.map(\.id) == ["solo"])
        if seedTree {
            let tree = try #require(sidebarTree)
            #expect(Set(tree.roots.map(\.id)) == ["own", "empty-parent"])
            #expect(tree.childrenByParentID["own"]?.map(\.id) == ["child"])
            #expect(tree.childrenByParentID["absent"]?.map(\.id) == ["orphan"])
        } else if sidebarTree != nil {
            Issue.record("The ordinary root-only read must not acquire the startup tree")
        }
        #expect(trace.counts.project == 1)
        #expect(trace.counts.standalone == 1)
    }

    @Test("Empty project is a complete snapshot; standalone and missing registry are distinct")
    func emptyAndStandaloneReadTargets() throws {
        let fixture = try Fixture()
        let connection = try #require(fixture.bridge.db.db)
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }

        let visit = UUID()
        let emptyResult = WorkspaceChatListRead.load(
            projectID: fixture.empty.id, selectionGeneration: visit, currentVisit: visit,
            selectedWorkspace: fixture.empty, workspaces: fixture.workspaces,
            seedSidebarTree: true, database: fixture.bridge
        )
        guard case let .project(workspace, roots, sidebar, standalone) = emptyResult else {
            Issue.record("Empty project is not a failed read")
            return
        }
        #expect(workspace == fixture.empty)
        #expect(roots.isEmpty)
        let snapshot = try #require(sidebar)
        #expect(snapshot.roots.isEmpty && snapshot.childrenByParentID.isEmpty)
        #expect(standalone.map(\.id) == ["solo"])
        #expect(trace.counts.project == 1)
        #expect(trace.counts.standalone == 1)

        let standaloneID = try #require(WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: fixture.standalone, workspaces: fixture.workspaces
        ))
        let soloResult = WorkspaceChatListRead.load(
            projectID: standaloneID, selectionGeneration: visit, currentVisit: visit,
            selectedWorkspace: fixture.standalone, workspaces: fixture.workspaces,
            seedSidebarTree: true, database: fixture.bridge
        )
        guard case let .standalone(solo) = soloResult else {
            Issue.record("Projectless group must only read standalone rows")
            return
        }
        #expect(solo.map(\.id) == ["solo"])
        #expect(trace.counts.project == 1)
        #expect(trace.counts.standalone == 2)

        let notRegistered = Workspace(id: "missing", name: "Missing", path: fixture.owner.path)
        #expect(WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: notRegistered, workspaces: fixture.workspaces) == nil)
        #expect(WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: nil, workspaces: fixture.workspaces) == nil)
        // The missing-selection branch in initializeDatabase merges this
        // existing standalone reader, without a project read.
        #expect(fixture.bridge.loadStandaloneSessions().map(\.id) == ["solo"])
        #expect(trace.counts.project == 1)
        #expect(trace.counts.standalone == 3)
    }

    @Test("A stale A→B→A receipt or relink rejects the read before any SQL")
    func staleSelectionDoesNotRead() throws {
        let fixture = try Fixture()
        let connection = try #require(fixture.bridge.db.db)
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }

        let oldVisit = UUID()
        let otherVisit = UUID()
        let returnedVisit = UUID()
        let relinkedRegistry = [Workspace(id: fixture.owner.id, name: "Relinked", path: fixture.other.path)]
        let relinked = WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: fixture.owner, workspaces: relinkedRegistry
        )
        #expect(relinked == nil)
        let outcomes = [
            WorkspaceChatListRead.load(
                projectID: fixture.owner.id, selectionGeneration: oldVisit, currentVisit: otherVisit,
                selectedWorkspace: fixture.other, workspaces: fixture.workspaces,
                seedSidebarTree: true, database: fixture.bridge),
            WorkspaceChatListRead.load(
                projectID: fixture.owner.id, selectionGeneration: oldVisit, currentVisit: returnedVisit,
                selectedWorkspace: fixture.owner, workspaces: fixture.workspaces,
                seedSidebarTree: true, database: fixture.bridge),
            WorkspaceChatListRead.load(
                projectID: fixture.owner.id, selectionGeneration: returnedVisit, currentVisit: returnedVisit,
                selectedWorkspace: fixture.owner, workspaces: relinkedRegistry,
                seedSidebarTree: true, database: fixture.bridge),
            WorkspaceChatListRead.load(
                projectID: fixture.owner.id, selectionGeneration: nil, currentVisit: otherVisit,
                selectedWorkspace: fixture.other, workspaces: fixture.workspaces,
                seedSidebarTree: false, database: fixture.bridge)
        ]
        for outcome in outcomes {
            guard case .ignored = outcome else {
                Issue.record("A stale or foreign projection must be ignored")
                return
            }
        }
        #expect(trace.counts.project == 0)
        #expect(trace.counts.standalone == 0)

        let accepted = WorkspaceChatListRead.load(
            projectID: fixture.other.id, selectionGeneration: otherVisit, currentVisit: otherVisit,
            selectedWorkspace: fixture.other, workspaces: fixture.workspaces,
            seedSidebarTree: true, database: fixture.bridge
        )
        guard case let .project(workspace, rows, _, standalone) = accepted else {
            Issue.record("Current visit must still be accepted")
            return
        }
        #expect(workspace == fixture.other)
        #expect((rows + standalone).map(\.id) == ["other", "solo"])
        #expect(trace.counts.project == 1)
        #expect(trace.counts.standalone == 1)
    }

    @Test("Retention after a failed read keeps only owner-confirmed existing rows")
    func retainedRowsRespectOwner() throws {
        let fixture = try Fixture()
        let visit = UUID()
        let loaded = WorkspaceChatListRead.load(
            projectID: fixture.owner.id, selectionGeneration: visit, currentVisit: visit,
            selectedWorkspace: fixture.owner, workspaces: fixture.workspaces,
            seedSidebarTree: true, database: fixture.bridge
        )
        guard case let .project(_, roots, tree, standalone) = loaded else {
            Issue.record("Expected actual stored input rows")
            return
        }
        let displayed = roots + standalone
        let sidebar = try #require(tree)
        let connection = try #require(fixture.bridge.db.db)
        // Fail the exact row-read used by the startup wrapper, on this private
        // SQLite database only. Production still catches and logs at its usual boundary.
        try connection.run("ALTER TABLE sessions RENAME TO unavailable_sessions")
        do {
            _ = try fixture.bridge.readProjectSessionTreeThrowing(projectId: fixture.owner.path)
            Issue.record("A missing sessions table must throw, not return an empty snapshot")
            return
        } catch let error as SQLite.Result {
            try #require(error.description.contains("no such table: sessions"))
        }
        #expect(WorkspaceChatListRead.retainingRowsAfterFailure(
            displayed: displayed, cached: sidebar.roots, workspace: fixture.owner).map(\.id) == ["own", "solo"])
        #expect(WorkspaceChatListRead.retainingRowsAfterFailure(
            displayed: displayed, cached: [], workspace: fixture.other).map(\.id) == ["solo"])
        // Even a stale cached entry under a reused ID cannot prove its new path.
        let relinked = Workspace(id: fixture.owner.id, name: "Relinked", path: fixture.other.path)
        #expect(WorkspaceChatListRead.retainingRowsAfterFailure(
            displayed: displayed, cached: sidebar.roots, workspace: relinked).map(\.id) == ["solo"])
        try connection.run("ALTER TABLE unavailable_sessions RENAME TO sessions")
        let retrySnapshot = try fixture.bridge.readProjectSessionTreeThrowing(projectId: fixture.owner.path)
        let retried = try #require(retrySnapshot)
        #expect(retried.roots.map(\.id) == sidebar.roots.map(\.id))
        #expect(retried.childrenByParentID.mapValues { $0.map(\.id) }
            == sidebar.childrenByParentID.mapValues { $0.map(\.id) })
    }

    private struct Fixture {
        let owner: Workspace
        let other: Workspace
        let empty: Workspace
        let standalone: Workspace
        let bridge: DatabaseBridge
        var workspaces: [Workspace] { [owner, other, empty] }

        init() throws {
            // "user" below is just synthetic directory data, not an OS login.
            let home = FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-a02-\(UUID())", isDirectory: true)
                .appendingPathComponent("user", isDirectory: true)
            owner = Workspace(id: "owner", name: "Owner", path: home.appendingPathComponent("owner").path)
            other = Workspace(id: "other", name: "Other", path: home.appendingPathComponent("other").path)
            empty = Workspace(id: "empty", name: "Empty", path: home.appendingPathComponent("empty").path)
            let projectless = ChatSession.standaloneProjectKey
            standalone = Workspace(id: projectless, name: "Standalone", path: projectless)
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            _ = try #require(db.startupReadReceipt)
            bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
            for workspace in [owner, other, empty] {
                let path = ChatSession.normalizedPath(workspace.path)
                try db.insertProject(id: path, name: workspace.name, path: path)
            }
            try db.insertProject(id: projectless, name: "Standalone", path: projectless)
            let ownerPath = ChatSession.normalizedPath(owner.path)
            let otherPath = ChatSession.normalizedPath(other.path)
            try db.insertSession(id: "own", projectId: ownerPath, title: "Own", directory: ownerPath)
            try db.insertSession(id: "child", projectId: ownerPath, title: "Child",
                                 directory: ownerPath, parentSessionId: "own")
            try db.insertSession(id: "orphan", projectId: ownerPath, title: "Orphan",
                                 directory: ownerPath, parentSessionId: "absent")
            try db.insertSession(id: "empty-parent", projectId: ownerPath, title: "Existing sidebar root",
                                 directory: ownerPath, parentSessionId: "")
            try db.insertSession(id: "other", projectId: otherPath, title: "Other", directory: otherPath)
            try db.insertSession(id: "solo", projectId: projectless, title: "Solo", directory: projectless)
        }
    }
}

private final class ChatListStatementTrace: Sendable {
    struct Counts: Sendable { var project = 0; var standalone = 0 }
    private let storage = Mutex(Counts())
    var counts: Counts { storage.withLock { $0 } }

    func record(_ sql: String) {
        let query = sql.lowercased()
        guard query.hasPrefix("select "), query.contains("from \"sessions\""),
              query.contains("order by "), query.contains("\"updated_at\"") else { return }
        storage.withLock { counts in
            if query.contains(" where "), query.contains("\"project_id\"") {
                counts.project += 1
            } else if !query.contains(" where ") {
                counts.standalone += 1
            }
        }
    }
}
