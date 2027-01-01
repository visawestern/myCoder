import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Project backup snapshot and publication")
struct ProjectNamespaceBackupTests {
    @Test("Concurrent WAL commit cannot mix a session with stale messages and parts")
    func snapshotRemainsConsistentAcrossTables() throws {
        try withFixture { fixture in
            let manager = fixture.manager
            let sessions = manager.tableName(base: "sessions")
            let messages = manager.tableName(base: "messages")
            let parts = manager.tableName(base: "message_parts")
            let writer = try Connection(manager.databaseFileURL.path)
            let stage = fixture.directory.appendingPathComponent("snapshot.db")
            var mutation: Swift.Result<Void, any Error>?
            do {
                let destination = try Connection(stage.path)
                // Messages and parts precede sessions in the catalog. Commit
                // all three updates on a separate WAL connection just before copying sessions.
                destination.trace { sql in
                    guard mutation == nil, sql.hasPrefix("INSERT INTO \"\(sessions)\" SELECT") else { return }
                    mutation = Swift.Result {
                        try writer.transaction {
                            try writer.run("UPDATE \(sessions) SET title = 'new title' WHERE id = 's'")
                            try writer.run("UPDATE \(messages) SET content = 'newword' WHERE id = 'm'")
                            try writer.run("UPDATE \(parts) SET content = 'new part' WHERE id = 'p'")
                        }
                    }
                }
                defer { destination.trace(nil) }
                try ProjectNamespaceTransfer.copySnapshot(
                    from: manager.databaseFileURL, prefix: manager.tablePrefix, to: destination
                )
            }
            try #require(mutation).get()
            #expect(try writer.scalar("SELECT title FROM \(sessions) WHERE id = 's'") as? String == "new title")
            #expect(try writer.scalar("SELECT content FROM \(messages) WHERE id = 'm'") as? String == "newword")
            try expectOriginalBackup(stage, fixture: fixture)
        }
    }

    @Test("A failed snapshot leaves the previous complete backup byte-identical and restorable")
    func failedSnapshotPreservesPriorBackup() throws {
        try withFixture { fixture in
            try ProjectNamespaceTransfer.export(manager: fixture.manager, to: fixture.backup)
            let previous = try Data(contentsOf: fixture.backup)
            let before = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted()
            try fixture.manager.db.execute("DROP TABLE \(fixture.manager.tableName(base: "sessions"))")
            #expect(throws: (any Error).self) {
                try ProjectNamespaceTransfer.export(manager: fixture.manager, to: fixture.backup)
            }
            #expect(try Data(contentsOf: fixture.backup) == previous)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted() == before)
            try expectOriginalBackup(fixture.backup, fixture: fixture)
        }
    }

    @Test("Failed final rename leaves the previous backup untouched")
    func failedPublicationPreservesPriorBackup() throws {
        try withFixture { fixture in
            try ProjectNamespaceTransfer.export(manager: fixture.manager, to: fixture.backup)
            let previous = try Data(contentsOf: fixture.backup)
            let missing = fixture.directory.appendingPathComponent("missing-stage")
            #expect(throws: (any Error).self) {
                try ProjectNamespaceTransfer.publishBackup(missing, fixture.backup)
            }
            #expect(try Data(contentsOf: fixture.backup) == previous)
            try expectOriginalBackup(fixture.backup, fixture: fixture)
        }
    }

    @Test("A successful repeat replaces the previous backup with one complete, usable snapshot")
    func replacesOnlyAfterSuccessfulSnapshot() throws {
        try withFixture { fixture in
            try ProjectNamespaceTransfer.export(manager: fixture.manager, to: fixture.backup)
            try fixture.manager.db.run("UPDATE \(fixture.manager.tableName(base: "sessions")) SET title = 'next title'")
            try ProjectNamespaceTransfer.export(manager: fixture.manager, to: fixture.backup)
            let restored = try restore(fixture.backup, fixture: fixture)
            #expect(try restored.getAllSessions().map(\.title) == ["next title"])
            #expect(try restored.getMessages(sessionId: "s").map(\.content) == ["oldword"])
            #expect(try restored.getMessageParts(messageId: "m").map(\.content) == ["old part"])
        }
    }

    private struct Fixture {
        let directory: URL
        let manager: ProjectDatabaseManager
        let backup: URL
    }

    /// - Input: a test body that uses fictional data only.
    /// - Output: none.
    /// - What: creates and removes an isolated SQLite project and backup directory.
    /// - Dependencies: FileManager, ProjectDatabaseManager.
    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let directory = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("project-backup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            if FileManager.default.fileExists(atPath: directory.path) {
                do { try FileManager.default.removeItem(at: directory) }
                catch { Issue.record("Could not remove test fixture: \(error)") }
            }
        }
        let manager = try ProjectDatabaseManager.openConnection(
            atFileURL: directory.appendingPathComponent("source 'é?%.db"),
            projectPath: directory.path,
            tablePrefix: "p_0000000000000001"
        )
        try manager.insertSession(id: "s", title: "old title", directory: directory.path)
        try manager.insertMessage(id: "m", sessionId: "s", role: "user", content: "oldword", isFinished: true)
        try manager.insertMessagePart(id: "p", messageId: "m", type: "text", content: "old part", sequenceOrder: 0)
        try manager.db.run("UPDATE \(manager.tableName(base: "messages")) SET rowid = 41 WHERE id = 'm'")
        try manager.db.execute("CREATE TABLE p_0000000000000002_sessions(id TEXT PRIMARY KEY)")
        try body(Fixture(directory: directory, manager: manager,
                         backup: directory.appendingPathComponent("backup.db")))
    }

    /// - Input: completed backup and its fixture.
    /// - Output: none.
    /// - What: checks both the backup's search index and the restored related records.
    /// - Dependencies: SQLite, ProjectNamespaceTransfer, Swift Testing.
    private func expectOriginalBackup(_ url: URL, fixture: Fixture) throws {
        let indexed = try Connection(url.path, readonly: true)
        let messages = fixture.manager.tableName(base: "messages")
        let fts = fixture.manager.tableName(base: "messages_fts")
        #expect(try indexed.scalar("SELECT rowid FROM \(messages) WHERE id = 'm'") as? Int64 == 41)
        #expect(try indexed.scalar("""
            SELECT m.id FROM \(messages) m JOIN \(fts) f ON f.rowid = m.rowid WHERE \(fts) MATCH 'oldword'
            """) as? String == "m")
        #expect(try indexed.scalar("SELECT count(*) FROM sqlite_master WHERE name = 'p_0000000000000002_sessions'") as? Int64 == 0)
        let restored = try restore(url, fixture: fixture)
        #expect(try restored.getAllSessions().map(\.title) == ["old title"])
        #expect(try restored.getMessages(sessionId: "s").map(\.content) == ["oldword"])
        #expect(try restored.getMessageParts(messageId: "m").map(\.content) == ["old part"])
    }

    /// - Input: backup and fixture with a private directory.
    /// - Output: a freshly restored project manager.
    /// - What: exercises the production restore path without touching the live source.
    /// - Dependencies: ProjectDatabaseManager, ProjectNamespaceTransfer.
    private func restore(_ url: URL, fixture: Fixture) throws -> ProjectDatabaseManager {
        let restored = try ProjectDatabaseManager.openConnection(
            atFileURL: fixture.directory.appendingPathComponent("restored.db"),
            projectPath: fixture.directory.path,
            tablePrefix: fixture.manager.tablePrefix
        )
        try ProjectNamespaceTransfer.replace(from: url, into: restored)
        return restored
    }
}
