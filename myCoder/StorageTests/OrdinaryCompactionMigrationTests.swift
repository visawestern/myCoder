import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Ordinary compaction v16 migration and backup boundary", .serialized)
struct OrdinaryCompactionMigrationTests {
    @Test("Fresh current schema has exact v16 archive namespace and no inferred history")
    func fresh() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
        try OrdinaryWireLedgerSchema.verify(on: sql)
        try OrdinaryCompactionArchiveSchema.verify(on: sql)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 0)
        #expect(db.startupReadReceipt != nil)
    }

    @Test("Failed pre-v16 backup leaves v15 and original raw bytes unchanged; retry is additive")
    func failedBackupLeavesOldSchema() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-compaction-v16-failed-backup")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let backup = url.appendingPathExtension("pre-v16-backup")
        let companion = URL(fileURLWithPath: backup.path + "-wal")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [String]
        do {
            let sql = try #require(db.db)
            try downgradeFixtureToV15(sql)
            before = try raw(sql)
        }
        db.disconnectForReset()
        let sentinel = Data("synthetic backup collision".utf8)
        try sentinel.write(to: companion)
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        do {
            let sql = try #require(db.db)
            try assertV15(sql, before: before)
            #expect(try Data(contentsOf: companion) == sentinel)
            #expect(!FileManager.default.fileExists(atPath: backup.path))
        }
        db.disconnectForReset()
        try FileManager.default.removeItem(at: companion)
        db.reopenAfterReset()
        try assertV16(db, before: before, backup: backup)
    }

    private enum IncompatibleBackup: String, CaseIterable, Sendable {
        case corrupt, newer, inertV15Fence
    }

    @Test("Existing corrupt or structurally incompatible pre-v16 backup never installs archive", arguments: IncompatibleBackup.allCases)
    private func invalidCanonicalBackupThenRetry(kind: IncompatibleBackup) throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-compaction-v16-invalid-canonical")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let backup = url.appendingPathExtension("pre-v16-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [String]
        do {
            let sql = try #require(db.db)
            try downgradeFixtureToV15(sql)
            before = try raw(sql)
        }
        db.disconnectForReset()
        if kind == .corrupt {
            try Data("not a SQLite predecessor".utf8).write(to: backup)
        } else {
            let otherURL = scratch.appendingPathComponent("incompatible.sqlite")
            let other = DatabaseManager(preparingAt: otherURL)
            defer { other.disconnectForReset() }
            let sql = try #require(other.db)
            if kind == .inertV15Fence {
                try downgradeFixtureToV15(sql)
                try sql.execute("""
                    DROP TRIGGER ordinary_wire_assistant_write_fence;
                    CREATE TRIGGER ordinary_wire_assistant_write_fence BEFORE UPDATE ON messages BEGIN SELECT 1; END;
                    """)
            }
            #expect(try MigrationBackupWriter.write(from: sql, at: otherURL, to: backup) == .published)
        }
        let invalidBytes = try Data(contentsOf: backup)
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        do {
            let sql = try #require(db.db)
            try assertV15(sql, before: before)
            #expect(try Data(contentsOf: backup) == invalidBytes)
            // Only this synthetic test fixture is deliberately replaced.
            try FileManager.default.removeItem(at: backup)
            #expect(try MigrationBackupWriter.write(from: sql, at: url, to: backup) == .published)
        }
        let valid = try Data(contentsOf: backup)
        db.disconnectForReset()
        db.reopenAfterReset()
        try assertV16(db, before: before, backup: backup)
        #expect(try Data(contentsOf: backup) == valid)
    }

    @Test("Stamped v16 missing namespace fails preparation without healing or rewriting")
    func missingStampedArchive() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-compaction-v16-missing")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager(preparingAt: scratch.appendingPathComponent("fixture.sqlite"))
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [String]
        do {
            let sql = try #require(db.db)
            before = try raw(sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>16")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(16,1704067200)")
            try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 16)
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_compaction_*'") as? Int64 == 0)
        #expect(try raw(sql) == before)
    }

    @Test("Partial or colliding archive cannot be installed around existing raw history")
    func partialNamespace() throws {
        let db = DatabaseManager.createInMemory()
        try seed(db)
        let sql = try #require(db.db)
        let before = try raw(sql)
        try sql.execute("DROP TRIGGER ordinary_compaction_archive_delete_source")
        #expect(throws: OrdinaryCompactionJournalError.invalidSchema) {
            try OrdinaryCompactionArchiveSchema.ensure(on: sql)
        }
        #expect(try sql.scalar("SELECT name FROM sqlite_schema WHERE name='ordinary_compaction_archive_delete_source'") == nil)
        #expect(try raw(sql) == before)
    }

    private func seed(_ db: DatabaseManager) throws {
        try db.insertProject(id: "fixture-project", name: "Fixture", path: "/synthetic/v16")
        try db.insertSession(id: "fixture-chat", projectId: "fixture-project", title: "Fixture", directory: "/synthetic/v16")
        try db.insertMessage(id: "u", sessionId: "fixture-chat", role: "user", content: "Fixture user")
        try db.insertMessage(id: "a", sessionId: "fixture-chat", role: "assistant", content: "Fixture reply")
        try db.insertMessagePart(id: "p", messageId: "a", type: "tool_call", toolName: "fixture", toolArgs: "{}",
            toolResult: "", toolCallId: "call", sequenceOrder: 0)
        let sql = try #require(db.db)
        try sql.run("UPDATE messages SET content=CAST(? AS TEXT) WHERE id='u'", Blob(bytes: Array("Fixture\0raw".utf8)))
    }

    private func downgradeFixtureToV15(_ sql: Connection) throws {
        try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
        try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
        try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
        try sql.run("DELETE FROM schema_version WHERE version>15")
        try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(15,1704067200)")
        try OrdinaryWireLedgerSchema.verify(on: sql)
    }

    private func assertV15(_ sql: Connection, before: [String]) throws {
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 15)
        try OrdinaryWireLedgerSchema.verify(on: sql)
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_compaction_*'") as? Int64 == 0)
        #expect(try raw(sql) == before)
    }

    private func assertV16(_ db: DatabaseManager, before: [String], backup: URL) throws {
        #expect(db.startupReadReceipt != nil)
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
        try OrdinaryWireLedgerSchema.verify(on: sql)
        try OrdinaryCompactionArchiveSchema.verify(on: sql)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 0)
        #expect(try raw(sql) == before)
        let prior = try Connection(backup.path, readonly: true)
        try assertV15(prior, before: before)
    }

    private func raw(_ sql: Connection) throws -> [String] {
        let messages = try SQLiteSafeQuery.rows(sql.prepare("""
            SELECT CAST(rowid AS TEXT)||':'||id||':'||hex(CAST(content AS BLOB))||':'||is_finished
            FROM messages ORDER BY rowid
            """)).compactMap { $0.first as? String }
        let parts = try SQLiteSafeQuery.rows(sql.prepare("""
            SELECT CAST(rowid AS TEXT)||':'||id||':'||message_id||':'||typeof(tool_result)||':'||hex(CAST(tool_result AS BLOB))
            FROM message_parts ORDER BY rowid
            """)).compactMap { $0.first as? String }
        return messages + parts
    }
}
