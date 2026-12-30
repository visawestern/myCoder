import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Actual cold registered direct project namespace before outgoing schema pin")
struct ColdDirectProjectNamespaceTests {
    @Test("Cold saved owner prepares full namespace before actual later project manager/snapshot open; warm repeat does not write")
    func completeNamespaceBeforeExecutorOpen() throws {
        let scratch = try TestDatabaseScratch.directory("cold-direct-namespace")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let project = scratch.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let root = ChatSession.normalizedPath(project.path)
        let file = scratch.appendingPathComponent("program.sqlite")
        let db = DatabaseManager(preparingAt: file)
        defer { db.disconnectForReset() }
        let observer = try Connection(file.path, readonly: true)
        let owner = UUID().uuidString
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: owner, projectId: root, title: "Cold", directory: root)
        let generation = try #require(db.startupReadReceipt)
        let old = try db.readOrdinaryHistoryScope(sessionID: owner, expectedDirectory: root, expectedGeneration: generation)
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
        let snapshotTable = "\(prefix)_snapshots"
        #expect(try observer.scalar("SELECT 1 FROM sqlite_master WHERE name=?", snapshotTable) == nil)
        let captured = try db.prepareDirectProjectNamespace(before: old)
        #expect(captured.owner == old.owner && captured.storage.generation == old.storage.generation)
        #expect(captured.storage.schemaVersion > old.storage.schemaVersion)
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == captured.storage.schemaVersion)
        #expect(try observer.scalar("SELECT 1 FROM sqlite_master WHERE name=?", snapshotTable) as? Int64 == 1)

        // This is the exact constructor used by ProjectUndoManager's pooled project open.
        // Supply only the synthetic file instead of the process-global default home.
        let manager = try ProjectDatabaseManager.openConnection(atFileURL: file, projectPath: root, tablePrefix: prefix)
        let stable = try manager.stableProjectId()
        let beforeFirstLazy = try manager.db.scalar("PRAGMA schema_version") as? Int64
        try ProjectSnapshotManager.createTable(db: manager.db, table: snapshotTable)
        try ProjectSideTableSchema.createAll(db: manager.db, tablePrefix: prefix)
        #expect(beforeFirstLazy == captured.storage.schemaVersion)
        #expect(try manager.db.scalar("PRAGMA schema_version") as? Int64 == captured.storage.schemaVersion)
        #expect(try manager.stableProjectId() == stable)
        let program = try #require(db.db)
        let changed = program.totalChanges
        #expect(try db.prepareDirectProjectNamespace(before: captured).storage == captured.storage)
        #expect(program.totalChanges == changed)
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == captured.storage.schemaVersion)

        let upgraded = try replaceObsoleteTriggerWithinOwnedPreflight(manager: manager, database: db,
            owner: owner, root: root, generation: generation)

        // A changed persisted route with the same root/session/schema cannot reuse the cache.
        try db.setSessionRoute(sessionId: owner, projectPath: "/foreign-synthetic")
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try db.prepareDirectProjectNamespace(before: upgraded)
        }
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == upgraded.storage.schemaVersion)
    }

    /// - Input: the already opened synthetic file namespace with a genuine saved direct owner.
    /// - Output: actual post-upgrade scope with working search, not a nested SQLite transaction failure.
    /// - What: exercise old unconditional FTS update trigger replacement under the owner's immediate lock.
    /// - Dependencies: existing real project message/search behavior and prepared namespace capture.
    private func replaceObsoleteTriggerWithinOwnedPreflight(manager: ProjectDatabaseManager, database: DatabaseManager,
        owner: String, root: String, generation: DatabaseStartupReadReceipt) throws -> OrdinaryStoredHistoryScope {
        let table = manager.tableName(base: "messages")
        let index = manager.tableName(base: "messages_fts")
        let trigger = manager.tableName(base: "messages_au")
        try manager.insertSession(id: "fts-session", title: "Fixture", directory: root)
        try manager.insertMessage(id: "fts-message", sessionId: "fts-session", role: "assistant",
            content: "originalword", isFinished: false)
        #expect(try manager.searchMessages(query: "originalword") == ["fts-message"])
        try manager.db.run("UPDATE \(index) SET session_title='receipt'")
        try manager.db.execute("DROP TRIGGER \(trigger)")
        try manager.db.execute("""
            CREATE TRIGGER \(trigger) AFTER UPDATE ON \(table) BEGIN
                DELETE FROM \(index) WHERE rowid=old.rowid;
                INSERT INTO \(index)(rowid,content,session_title,file_paths,tool_names) VALUES(new.rowid,new.content,'','','');
            END
            """)
        let before = try database.readOrdinaryHistoryScope(sessionID: owner, expectedDirectory: root, expectedGeneration: generation)
        let upgraded = try database.prepareDirectProjectNamespace(before: before)
        #expect(upgraded.storage.schemaVersion > before.storage.schemaVersion)
        let changes = manager.db.totalChanges
        try manager.db.run("UPDATE \(table) SET content=content WHERE id='fts-message'")
        #expect(manager.db.totalChanges - changes == 1)
        #expect(try manager.db.scalar("SELECT session_title FROM \(index)") as? String == "receipt")
        try manager.insertMessage(id: "fts-message", sessionId: "fts-session", role: "assistant",
            content: "newword", isFinished: true)
        #expect(try manager.searchMessages(query: "newword") == ["fts-message"])
        #expect(try manager.searchMessages(query: "originalword").isEmpty)
        let reopened = try ProjectDatabaseManager.openConnection(atFileURL: manager.databaseFileURL,
            projectPath: root, tablePrefix: manager.tablePrefix)
        #expect(try reopened.db.scalar("PRAGMA schema_version") as? Int64 == upgraded.storage.schemaVersion)
        return upgraded
    }

    @Test("Foreign/archived/managed exact registered owner fails before creating any namespace")
    func activeRegisteredOwnerBeforeNamespaceDDL() throws {
        let scratch = try TestDatabaseScratch.directory("cold-direct-namespace-denials")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let candidate = scratch.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        let root = ChatSession.normalizedPath(candidate.path)
        let db = DatabaseManager(preparingAt: scratch.appendingPathComponent("program.sqlite"))
        defer { db.disconnectForReset() }
        let session = UUID().uuidString
        let owner = try #require(db.db)
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: session, projectId: root, title: "Cold", directory: root)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root, expectedGeneration: generation)
        let table = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root) + "_snapshots"
        try owner.run("UPDATE main.projects SET archived_at=1 WHERE id=? COLLATE BINARY", root)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) { try db.prepareDirectProjectNamespace(before: scope) }
        try owner.run("UPDATE main.projects SET archived_at=NULL WHERE id=? COLLATE BINARY", root)
        try owner.run("UPDATE main.sessions SET subagent_status='completed' WHERE id=? COLLATE BINARY", session)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) { try db.prepareDirectProjectNamespace(before: scope) }
        #expect(try owner.scalar("SELECT 1 FROM sqlite_master WHERE name=?", table) == nil)
        #expect(try owner.scalar("PRAGMA schema_version") as? Int64 == scope.storage.schemaVersion)
    }
}
