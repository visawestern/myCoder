import Foundation
import SQLite
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Passive workspace read keeps exact stored owner keys")
struct WorkspaceChatListExactOwnerTests {
    @Test("Canonical Unicode aliases cannot select another workspace's rows")
    func aliasesDoNotAuthorizeProjection() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-workspace-key-\(UUID())", isDirectory: true)
        let registered = Workspace(
            id: "project-\u{00E9}", name: "Owner",
            path: home.path + "/root-\u{00E9}")
        let aliasID = registered.id.decomposedStringWithCanonicalMapping
        let aliasPath = registered.path.decomposedStringWithCanonicalMapping
        try #require(aliasID == registered.id && !aliasID.utf8.elementsEqual(registered.id.utf8))
        try #require(aliasPath == registered.path && !aliasPath.utf8.elementsEqual(registered.path.utf8))
        let wrongID = Workspace(id: aliasID, name: "ID alias", path: registered.path)
        let wrongPath = Workspace(id: registered.id, name: "Path alias", path: aliasPath)
        let workspaces = [registered]

        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        _ = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let key = ChatSession.normalizedPath(registered.path)
        try db.insertProject(id: key, name: registered.name, path: key)
        try db.insertSession(id: "own", projectId: key, title: "Own", directory: key)

        let connection = try #require(db.db)
        let trace = SessionReadTrace()
        connection.trace(trace.record)
        defer { connection.trace(nil) }
        let visit = UUID()

        func load(_ target: String, selected: Workspace) -> WorkspaceChatListRead.Outcome {
            WorkspaceChatListRead.load(
                projectID: target, selectionGeneration: visit, currentVisit: visit,
                selectedWorkspace: selected, workspaces: workspaces,
                seedSidebarTree: true, database: bridge)
        }

        #expect(WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: wrongID, workspaces: workspaces) == nil)
        #expect(WorkspaceChatListRead.restoredProjectID(
            selectedWorkspace: wrongPath, workspaces: workspaces) == nil)
        #expect(WorkspaceChatListRead.deferredSidebarTarget(
            requested: wrongID, workspaces: workspaces) == nil)
        let relink = try #require(WorkspaceChatListRead.deferredSidebarTarget(
            requested: wrongPath, workspaces: workspaces))
        #expect(relink.force)
        #expect(relink.workspace.path.utf8.elementsEqual(registered.path.utf8))

        for outcome in [
            load(aliasID, selected: registered),
            load(aliasPath, selected: registered),
            load(registered.id, selected: wrongID),
            load(registered.id, selected: wrongPath),
        ] {
            guard case .ignored = outcome else {
                Issue.record("A byte-different owner alias must not return any projection")
                return
            }
        }
        #expect(trace.count == 0)

        for key in [registered.id, registered.path] {
            guard case let .project(owner, rows, _, _) = load(key, selected: registered) else {
                Issue.record("The exact registered owner should still read its project")
                return
            }
            #expect(owner.id.utf8.elementsEqual(registered.id.utf8))
            #expect(rows.map(\.id) == ["own"])
        }
        #expect(trace.count > 0)
    }

    @Test("Failed-read retention requires exact stored session keys and normalized roots")
    func failureRetentionDoesNotAdoptAliasRows() throws {
        let root = FileManager.default.temporaryDirectory.path
            + "/mycoder-retained-key-\(UUID())/root-\u{00E9}"
        let owner = Workspace(id: "project", name: "Owner", path: root)
        let current = ChatSession(id: "chat-\u{00E9}", directory: root + "/.")
        let aliasID = current.id.decomposedStringWithCanonicalMapping
        try #require(aliasID == current.id && !aliasID.utf8.elementsEqual(current.id.utf8))
        let alias = ChatSession(id: aliasID, directory: root)
        let standalone = ChatSession(id: "solo", directory: ChatSession.standaloneProjectKey)
        let child = ChatSession(id: "nested", directory: root, parentSessionID: current.id)
        let foreign = ChatSession(id: current.id, directory: root + "/foreign")

        // Existing path normalization still recognizes syntactic aliases;
        // it does not authorize a canonically equal but byte-different ID.
        let retained = WorkspaceChatListRead.retainingRowsAfterFailure(
            displayed: [alias, current, standalone, child, foreign], cached: [current, child], workspace: owner)
        #expect(retained.map { Data($0.id.utf8) } == [Data(current.id.utf8), Data(standalone.id.utf8)])
        #expect(WorkspaceChatListRead.retainingRowsAfterFailure(
            displayed: [current, standalone], cached: [foreign], workspace: owner).map(\.id) == ["solo"])

        // Platform path normalization may collapse a spelling to the same
        // actual root. If it preserves two different UTF-8 keys, the other
        // key is not authorized just because Swift considers both equal.
        let aliasRoot = root.decomposedStringWithCanonicalMapping
        let normalizedRoot = ChatSession.normalizedPath(root)
        let normalizedAliasRoot = ChatSession.normalizedPath(aliasRoot)
        let aliasRootRow = ChatSession(id: current.id, directory: aliasRoot)
        let actual = WorkspaceChatListRead.retainingRowsAfterFailure(
            displayed: [aliasRootRow, standalone], cached: [current], workspace: owner)
        let sameRoot = normalizedRoot.utf8.elementsEqual(normalizedAliasRoot.utf8)
        #expect(actual.map(\.id) == (sameRoot ? [current.id, "solo"] : ["solo"]))
    }
}

private final class SessionReadTrace: Sendable {
    private let reads = Mutex(0)
    var count: Int { reads.withLock { $0 } }

    func record(_ sql: String) {
        let query = sql.lowercased()
        if query.hasPrefix("select "), query.contains("from \"sessions\"") {
            reads.withLock { $0 += 1 }
        }
    }
}
