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

    @Test("A startup snapshot also satisfies a queued sidebar read, including a successful empty tree",
          arguments: [true, false])
    func seededStartupTreeAvoidsSecondSidebarRead(nonemptyProject: Bool) throws {
        let fixture = try Fixture()
        let workspace = nonemptyProject ? fixture.owner : fixture.empty
        let connection = try #require(fixture.bridge.db.db)
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }

        // The sidebar could have requested a load before startup seeded the
        // caches. Its queued work must consult current cache presence again.
        var rootsByID: [String: [ChatSession]] = [:]
        var childrenByPath: [String: [String: [ChatSession]]] = [:]
        func needsRead(force: Bool = false) -> Bool {
            WorkspaceChatListRead.needsSidebarTreeRead(
                hasRoots: rootsByID[workspace.id] != nil,
                hasChildren: childrenByPath[workspace.path] != nil, force: force
            )
        }
        func requestedRead(force: Bool = false) -> DatabaseBridge.SessionTreeSnapshot? {
            WorkspaceChatListRead.readSidebarTreeIfNeeded(
                hasRoots: rootsByID[workspace.id] != nil,
                hasChildren: childrenByPath[workspace.path] != nil, force: force,
                read: { fixture.bridge.readProjectSessionTree(projectId: workspace.path) }
            )
        }
        #expect(needsRead())
        let visit = UUID()
        let target = try #require(WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: workspace, workspaces: fixture.workspaces
        ))
        let startup = WorkspaceChatListRead.load(
            projectID: target, selectionGeneration: visit, currentVisit: visit,
            selectedWorkspace: workspace, workspaces: fixture.workspaces,
            seedSidebarTree: true, database: fixture.bridge
        )
        guard case let .project(owner, _, tree, standalone) = startup else {
            Issue.record("Startup did not provide a project projection")
            return
        }
        #expect(owner == workspace)
        #expect(standalone.map(\.id) == ["solo"])
        let seeded = try #require(tree)
        let expectedRoots: Set<String> = nonemptyProject ? ["own", "empty-parent"] : []
        let expectedChildren: Set<String> = nonemptyProject ? ["own", "absent"] : []
        #expect(Set(seeded.roots.map(\.id)) == expectedRoots)
        #expect(Set(seeded.childrenByParentID.keys) == expectedChildren)
        rootsByID[workspace.id] = seeded.roots
        childrenByPath[workspace.path] = seeded.childrenByParentID

        #expect(!needsRead())
        #expect(requestedRead() == nil)
        #expect(trace.counts.project == 1)
        #expect(trace.counts.standalone == 1)

        // Explicit refresh and either missing component are positive controls,
        // not a blanket ban on rereading the local tree.
        #expect(needsRead(force: true))
        let forced = try #require(requestedRead(force: true))
        #expect(forced.roots.map(\.id) == seeded.roots.map(\.id))
        #expect(forced.childrenByParentID.mapValues { $0.map(\.id) }
            == seeded.childrenByParentID.mapValues { $0.map(\.id) })
        #expect(trace.counts.project == 2)

        rootsByID.removeValue(forKey: workspace.id)
        #expect(needsRead())
        let missingRoots = try #require(requestedRead())
        #expect(missingRoots.roots.map(\.id) == seeded.roots.map(\.id))
        rootsByID[workspace.id] = missingRoots.roots
        #expect(trace.counts.project == 3)

        childrenByPath.removeValue(forKey: workspace.path)
        #expect(needsRead())
        let missingChildren = try #require(requestedRead())
        #expect(missingChildren.childrenByParentID.mapValues { $0.map(\.id) }
            == seeded.childrenByParentID.mapValues { $0.map(\.id) })
        #expect(trace.counts.project == 4)
        #expect(trace.counts.standalone == 1)
    }

    @Test("A failed sidebar read is not a successful empty cache and remains retryable")
    func failedSidebarReadRemainsRetryable() throws {
        let fixture = try Fixture()
        let connection = try #require(fixture.bridge.db.db)
        let path = fixture.owner.path
        try connection.run("ALTER TABLE sessions RENAME TO unavailable_sessions")
        var attempts = 0
        var errorDescription: String?
        func read() -> DatabaseBridge.SessionTreeSnapshot? {
            attempts += 1
            do {
                // Identical throwing row source as production's wrapper;
                // avoid writing its diagnostic to a machine-user directory.
                return try fixture.bridge.readProjectSessionTreeThrowing(projectId: path)
            } catch {
                errorDescription = String(describing: error)
                return nil
            }
        }
        let failure = WorkspaceChatListRead.readSidebarTreeIfNeeded(
            hasRoots: false, hasChildren: false, force: false, read: read
        )
        #expect(failure == nil)
        #expect(errorDescription?.contains("no such table: sessions") == true)
        #expect(attempts == 1)
        #expect(WorkspaceChatListRead.needsSidebarTreeRead(
            hasRoots: false, hasChildren: false, force: false
        ))

        try connection.run("ALTER TABLE unavailable_sessions RENAME TO sessions")
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }
        let retry = try #require(WorkspaceChatListRead.readSidebarTreeIfNeeded(
            hasRoots: false, hasChildren: false, force: false, read: read
        ))
        #expect(Set(retry.roots.map(\.id)) == ["own", "empty-parent"])
        #expect(retry.childrenByParentID["own"]?.map(\.id) == ["child"])
        #expect(attempts == 2)

        // Both components are now available, so another mount must not invoke
        // the reader that just succeeded.
        #expect(WorkspaceChatListRead.readSidebarTreeIfNeeded(
            hasRoots: true, hasChildren: true, force: false, read: read
        ) == nil)
        #expect(attempts == 2)
        #expect(trace.counts.project == 1)
        #expect(trace.counts.standalone == 0)
    }

    @MainActor
    @Test("A mount queued before local startup waits for the real tree, then avoids a second read",
          arguments: [true, false])
    func reverseStartupOrderUsesOneRead(nonempty: Bool) async throws {
        let fixture = try Fixture()
        let workspace = nonempty ? fixture.owner : fixture.empty
        let connection = try #require(fixture.bridge.db.db)
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }

        let gate = LocalSidebarStartupReadGate()
        #expect(!gate.shouldWait(force: false))
        gate.begin()
        #expect(gate.shouldWait(force: false))

        var cachedTree: DatabaseBridge.SessionTreeSnapshot?
        let receipt = LocalSidebarStartupReadTestReceipt()
        let pending = Task { @MainActor in
            let ready = await gate.waitUntilReady()
            guard receipt.recordReadiness(ready) else { return }
            guard let target = WorkspaceChatListRead.deferredSidebarTarget(
                requested: workspace, workspaces: fixture.workspaces
            ) else {
                receipt.outcome = .unexpected("Deferred local project was missing")
                return
            }
            var attempted = false
            let result = WorkspaceChatListRead.readSidebarTreeIfNeeded(
                hasRoots: cachedTree != nil, hasChildren: cachedTree != nil, force: target.force,
                read: {
                    attempted = true
                    return fixture.bridge.readProjectSessionTree(projectId: target.workspace.path)
                }
            )
            receipt.outcome = !attempted && result == nil ? .cached : .unexpected("Cached project was read again")
        }
        defer {
            pending.cancel()
            gate.finish()
        }
        try await waitForReadCount(gate, expected: 1)
        #expect(trace.counts.project == 0 && trace.counts.standalone == 0)

        let visit = UUID()
        let startup = WorkspaceChatListRead.load(
            projectID: workspace.id, selectionGeneration: visit, currentVisit: visit,
            selectedWorkspace: workspace, workspaces: fixture.workspaces,
            seedSidebarTree: true, database: fixture.bridge
        )
        guard case let .project(owner, _, tree, standalone) = startup else {
            Issue.record("Expected a valid local startup projection")
            return
        }
        #expect(owner == workspace)
        #expect(standalone.map(\.id) == ["solo"])
        guard let tree else {
            Issue.record("Expected startup projection to seed the sidebar tree")
            return
        }
        cachedTree = tree
        let expectedRoots: Set<String> = nonempty ? ["own", "empty-parent"] : []
        #expect(Set(cachedTree?.roots.map(\.id) ?? []) == expectedRoots)
        #expect(trace.counts.project == 1 && trace.counts.standalone == 1)

        gate.finish()
        let completed = try await receipt.requireOutcome("cached mount")
        #expect(completed == .cached)
        #expect(!gate.shouldWait(force: false) && gate.waitingReadCount == 0)
        #expect(trace.counts.project == 1 && trace.counts.standalone == 1)
    }

    @MainActor
    @Test("Startup release permits a missing-cache retry and cancellation affects only one waiter")
    func forceAndRetrySurviveStartupWait() async throws {
        let fixture = try Fixture()
        let connection = try #require(fixture.bridge.db.db)
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }

        let gate = LocalSidebarStartupReadGate()
        gate.begin()
        #expect(!gate.shouldWait(force: true))
        let forced = try #require(WorkspaceChatListRead.readSidebarTreeIfNeeded(
            hasRoots: true, hasChildren: true, force: true,
            read: { fixture.bridge.readProjectSessionTree(projectId: fixture.other.path) }
        ))
        #expect(forced.roots.map(\.id) == ["other"])
        #expect(trace.counts.project == 1)

        func request(_ receipt: LocalSidebarStartupReadTestReceipt) -> Task<Void, Never> {
            Task { @MainActor in
                let ready = await gate.waitUntilReady()
                guard receipt.recordReadiness(ready) else { return }
                // Hydration did not provide either cache for this project.
                let tree = WorkspaceChatListRead.readSidebarTreeIfNeeded(
                    hasRoots: false, hasChildren: false, force: false,
                    read: { fixture.bridge.readProjectSessionTree(projectId: fixture.owner.path) }
                )
                receipt.outcome = tree?.roots.contains(where: { $0.id == "own" }) == true
                    ? .readOwner : .unexpected("Retry did not return its own project")
            }
        }
        let cancelledReceipt = LocalSidebarStartupReadTestReceipt()
        let remainingReceipt = LocalSidebarStartupReadTestReceipt()
        let cancelled = request(cancelledReceipt)
        let remaining = request(remainingReceipt)
        defer {
            cancelled.cancel()
            remaining.cancel()
            gate.finish()
        }
        try await waitForReadCount(gate, expected: 2)
        cancelled.cancel()
        try await waitForReadCount(gate, expected: 1)
        let cancelledOutcome = try await cancelledReceipt.requireOutcome("cancelled mount")
        #expect(cancelledOutcome == .cancelled)
        #expect(gate.shouldWait(force: false) && trace.counts.project == 1)

        // Startup can finish without a seeded tree; the other mount still loads.
        gate.finish()
        let retryOutcome = try await remainingReceipt.requireOutcome("uncached retry")
        #expect(retryOutcome == .readOwner)
        #expect(trace.counts.project == 2 && trace.counts.standalone == 0)
        #expect(gate.waitingReadCount == 0)
    }

    @Test("A deferred mount resolves the registered path and never reuses the old path's cache")
    func deferredMountResolvesRelinkOrRemoval() throws {
        let fixture = try Fixture()
        let connection = try #require(fixture.bridge.db.db)
        let trace = ChatListStatementTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }

        #expect(WorkspaceChatListRead.deferredSidebarTarget(
            requested: fixture.owner, workspaces: [fixture.other]
        ) == nil)
        #expect(trace.counts.project == 0)
        let current = try #require(WorkspaceChatListRead.deferredSidebarTarget(
            requested: fixture.owner, workspaces: fixture.workspaces
        ))
        #expect(current.workspace == fixture.owner && !current.force)
        let relinked = Workspace(id: fixture.owner.id, name: "Relinked", path: fixture.other.path)
        let target = try #require(WorkspaceChatListRead.deferredSidebarTarget(
            requested: fixture.owner, workspaces: [relinked]
        ))
        #expect(target.workspace == relinked && target.force)
        let tree = try #require(WorkspaceChatListRead.readSidebarTreeIfNeeded(
            hasRoots: true, hasChildren: true, force: target.force,
            read: { fixture.bridge.readProjectSessionTree(projectId: target.workspace.path) }
        ))
        #expect(tree.roots.map(\.id) == ["other"] && trace.counts.project == 1)
    }

    @MainActor
    private func waitForReadCount(_ gate: LocalSidebarStartupReadGate, expected: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while gate.waitingReadCount != expected && ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(gate.waitingReadCount == expected)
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
