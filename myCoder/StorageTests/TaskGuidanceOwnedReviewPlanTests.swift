import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderCore

@Suite("G-A6 exact owned read-only review plan")
struct TaskGuidanceOwnedReviewPlanTests {
    @Test("Cold missing namespace is unavailable and does not create schema")
    func coldReadDoesNotWrite() throws {
        let fixture = try Fixture()
        let stamp = try fixture.stamp()
        let changes = fixture.sql.totalChanges
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { try fixture.read(stamp) }
        #expect(try fixture.sql.scalar("SELECT 1 FROM sqlite_master WHERE name=?", fixture.revisions) == nil)
        #expect(try fixture.stamp() == stamp && fixture.sql.totalChanges == changes)
        try fixture.createTables()
        let current = try fixture.stamp()
        let empty = try fixture.read(current)
        #expect(empty.items.isEmpty && !empty.sourceIdentity.isEmpty)
        #expect(try fixture.stamp() == current)
    }

    @Test("Only latest exact owner nodes, ordered criteria and dependencies, retain physical source identity")
    func currentExactPlanAndABA() throws {
        let fixture = try Fixture()
        try fixture.createTables()
        try fixture.revision("old", version: 1)
        try fixture.node("old-node", revision: "old", key: "OLD", title: "Previous", order: 0)
        try fixture.revision("current", version: 2)
        try fixture.node("n2", revision: "current", key: "T2", title: "Second", order: 2,
                         status: "running", criteria: #"["exact é","second"]"#)
        try fixture.node("n1", revision: "current", key: "T1", title: "First", order: 1, status: "done")
        try fixture.edge("dep", from: "n2", to: "n1")
        let stamp = try fixture.stamp(), changes = fixture.sql.totalChanges
        let first = try fixture.read(stamp)
        #expect(first.items.map(\.id) == ["T1", "T2"])
        #expect(first.items.map(\.title) == ["First", "Second"])
        #expect(first.items.map(\.status) == ["done", "running"])
        #expect(first.items[1].dependsOn == ["T1"] && first.items[1].isActive)
        #expect(first.items[1].acceptanceCriteria.map { Data($0.utf8) } ==
                [Data("exact é".utf8), Data("second".utf8)])
        #expect(try fixture.read(stamp).sourceIdentity == first.sourceIdentity)
        #expect(fixture.sql.totalChanges == changes)
        try fixture.sql.run("UPDATE \(fixture.nodes) SET status='failed' WHERE id='n2'")
        try fixture.sql.run("UPDATE \(fixture.nodes) SET status='running' WHERE id='n2'")
        let restored = try fixture.read(stamp)
        #expect(restored.items.map(\.status) == first.items.map(\.status))
        #expect(restored.sourceIdentity != first.sourceIdentity)
    }

    @Test("Foreign owner, schema change, malformed criteria and cross-revision edge refuse instead of returning a partial plan")
    func invalidEvidenceFailsClosed() throws {
        let fixture = try Fixture()
        try fixture.createTables()
        try fixture.revision("old", version: 1)
        try fixture.node("old", revision: "old", key: "OLD", title: "Old", order: 1)
        try fixture.revision("current", version: 2)
        try fixture.node("n1", revision: "current", key: "T1", title: "Current", order: 1)
        let stamp = try fixture.stamp()
        let foreign = OrdinaryStoredHistoryOwner(sessionID: fixture.owner.sessionID, storedProjectID: "/foreign",
                                                 storedDirectory: fixture.owner.storedDirectory)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try fixture.db.readTaskGuidanceReviewPlan(owner: foreign, expectedStorage: stamp)
        }
        try fixture.sql.run("UPDATE \(fixture.nodes) SET acceptance_criteria='[1]' WHERE id='n1'")
        #expect(throws: (any Error).self) { try fixture.read(stamp) }
        try fixture.sql.run("UPDATE \(fixture.nodes) SET acceptance_criteria=NULL WHERE id='n1'")
        try fixture.edge("bad", from: "n1", to: "old")
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { try fixture.read(stamp) }
        try fixture.sql.run("DELETE FROM \(fixture.edges) WHERE id='bad'")
        try fixture.sql.run("CREATE TABLE synthetic_unrelated_schema(id TEXT)")
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) { try fixture.read(stamp) }
    }

    @Test("Oversized fields and more than 256 nodes are rejected rather than truncated")
    func boundedPlanRefusesOversize() throws {
        let fixture = try Fixture()
        try fixture.createTables()
        try fixture.revision("current", version: 1)
        try fixture.node("n1", revision: "current", key: "T1", title: String(repeating: "x", count: 4097), order: 1)
        let stamp = try fixture.stamp()
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { try fixture.read(stamp) }
        try fixture.sql.run("DELETE FROM \(fixture.nodes)")
        for i in 0...256 {
            try fixture.node("n\(i)", revision: "current", key: "T\(i)", title: "Task", order: Int64(i))
        }
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { try fixture.read(stamp) }
    }

    private final class Fixture {
        let db = DatabaseManager.createInMemory()
        let sql: Connection
        let owner = OrdinaryStoredHistoryOwner(sessionID: "synthetic-review-plan",
            storedProjectID: "/synthetic/review-plan", storedDirectory: "/synthetic/review-plan")
        var revisions: String { ProjectTableNamespace.tableName(projectID: owner.storedDirectory, base: "spec_tz_revisions") }
        var nodes: String { ProjectTableNamespace.tableName(projectID: owner.storedDirectory, base: "spec_nodes") }
        var edges: String { ProjectTableNamespace.tableName(projectID: owner.storedDirectory, base: "spec_edges") }

        init() throws {
            sql = try #require(db.db)
            try db.insertProject(id: owner.storedProjectID, name: "Synthetic", path: owner.storedDirectory)
            try db.insertSession(id: owner.sessionID, projectId: owner.storedProjectID,
                                 title: "Synthetic", directory: owner.storedDirectory)
        }
        func stamp() throws -> LocalCommandStorageStamp {
            let generation = try #require(db.startupReadReceipt)
            return try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        }
        func read(_ stamp: LocalCommandStorageStamp) throws -> TaskGuidanceStoredReviewPlan {
            try db.readTaskGuidanceReviewPlan(owner: owner, expectedStorage: stamp)
        }
        func createTables() throws {
            // Isolated schema projection uses the real table/column identifiers;
            // no project manager, home directory or other global connection.
            try sql.run("""
                CREATE TABLE \(revisions)(id TEXT PRIMARY KEY,project_id TEXT NOT NULL,version INTEGER NOT NULL,
                  content_markdown TEXT NOT NULL,summary TEXT,source TEXT NOT NULL,parent_revision_id TEXT,created_at INTEGER NOT NULL)
                """)
            try sql.run("""
                CREATE TABLE \(nodes)(id TEXT PRIMARY KEY,project_id TEXT NOT NULL,revision_id TEXT NOT NULL,
                  external_key TEXT NOT NULL,title TEXT NOT NULL,description TEXT NOT NULL,kind TEXT NOT NULL,status TEXT NOT NULL,
                  sort_order INTEGER NOT NULL,acceptance_criteria TEXT,created_at INTEGER NOT NULL,updated_at INTEGER NOT NULL)
                """)
            try sql.run("""
                CREATE TABLE \(edges)(id TEXT PRIMARY KEY,project_id TEXT NOT NULL,from_node_id TEXT NOT NULL,
                  to_node_id TEXT NOT NULL,kind TEXT NOT NULL,created_at INTEGER NOT NULL)
                """)
        }
        func revision(_ id: String, version: Int64) throws {
            try sql.run("""
                INSERT INTO \(revisions)(id,project_id,version,content_markdown,source,created_at)
                VALUES(?,?,?,'Unused private synthetic markdown','fixture',?)
                """, id, owner.storedProjectID, version, version)
        }
        func node(_ id: String, revision: String, key: String, title: String, order: Int64,
                  status: String = "pending", criteria: String? = nil) throws {
            try sql.run("""
                INSERT INTO \(nodes)(id,project_id,revision_id,external_key,title,description,kind,status,
                  sort_order,acceptance_criteria,created_at,updated_at)
                VALUES(?,?,?,?,?,'Unused synthetic description','task',?,?,?,1,1)
                """, id, owner.storedProjectID, revision, key, title, status, order, criteria)
        }
        func edge(_ id: String, from: String, to: String) throws {
            try sql.run("INSERT INTO \(edges)(id,project_id,from_node_id,to_node_id,kind,created_at) VALUES(?,?,?,?,'depends_on',1)",
                        id, owner.storedProjectID, from, to)
        }
    }
}
