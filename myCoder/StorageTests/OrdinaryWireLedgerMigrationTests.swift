import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Ordinary wire v15 additive schema", .serialized)
struct OrdinaryWireLedgerMigrationTests {
    private enum Cell: Equatable {
        case null, integer(Int64), floating(UInt64), text(Data), blob(Data)
    }
    private enum FixtureFailure: Error { case unexpectedBinding }

    @Test("Fresh schema has exact empty ordinary ledger and no persisted permit")
    func fresh() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
        try OrdinaryWireLedgerSchema.verify(on: sql)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger") as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_wire_write_permit") as? Int64 == 0)
        #expect(db.startupReadReceipt != nil)
    }

    @Test("A real private v14 file migrates additively through v15 to current, preserving raw rows and pre-v15 backup")
    func migrateV14() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-wire-v14")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let oldReceipt = try #require(db.startupReadReceipt)
        try seed(db)
        let before: [[Cell]]
        do {
            let sql = try #require(db.db)
            // Isolated fixture only: reproduce old v14's exact absence of the
            // new schema rather than touching any ordinary application file.
            try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
            try OrdinaryWireLedgerSchema.dropForExplicitReset(on: sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>14")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(14,1704067200)")
            #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 14)
            before = try snapshot(sql)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        let receipt = try #require(db.startupReadReceipt)
        #expect(receipt != oldReceipt)
        do {
            let sql = try #require(db.db)
            #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
            try OrdinaryWireLedgerSchema.verify(on: sql)
            #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger") as? Int64 == 0)
            #expect(try snapshot(sql) == before)
            // Existing nonordinary assistant saves are not fenced simply
            // because the new schema exists.
            try db.insertMessage(id: "assistant-a", sessionId: "chat-a", role: "assistant", content: "Updated later")
            #expect(try sql.scalar("SELECT content FROM messages WHERE id='assistant-a'") as? String == "Updated later")
        }
        let backup = try Connection(url.appendingPathExtension("pre-v15-backup").path, readonly: true)
        #expect(try backup.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 14)
        #expect(try backup.scalar("SELECT name FROM sqlite_schema WHERE name='ordinary_wire_ledger'") == nil)
        #expect(try snapshot(backup) == before)
    }

    @Test("Failed pre-v15 backup leaves old schema and raw history unchanged until a valid retry")
    func failedBackupDoesNotInstallSchema() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-wire-v15-backup-failure")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backupURL = url.appendingPathExtension("pre-v15-backup")
        let sentinel = URL(fileURLWithPath: backupURL.path + "-wal")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [[Cell]]
        do {
            let sql = try #require(db.db)
            try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
            try OrdinaryWireLedgerSchema.dropForExplicitReset(on: sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>14")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(14,1704067200)")
            before = try snapshot(sql)
        }
        db.disconnectForReset()
        // Only this synthetic adjacent companion: exclusive backup publication
        // must refuse it without creating the canonical backup.
        let sentinelBytes = Data("synthetic conflicting backup companion".utf8)
        try sentinelBytes.write(to: sentinel)
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        do {
            let sql = try #require(db.db)
            #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 14)
            #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_wire_*'") as? Int64 == 0)
            #expect(try snapshot(sql) == before)
            #expect(try Data(contentsOf: sentinel) == sentinelBytes)
            #expect(!FileManager.default.fileExists(atPath: backupURL.path))
        }
        db.disconnectForReset()
        try FileManager.default.removeItem(at: sentinel)
        db.reopenAfterReset()
        let sql = try #require(db.db)
        #expect(db.startupReadReceipt != nil)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
        try OrdinaryWireLedgerSchema.verify(on: sql)
        #expect(try snapshot(sql) == before)
        let backup = try Connection(backupURL.path, readonly: true)
        #expect(try backup.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 14)
        #expect(try backup.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_wire_*'") as? Int64 == 0)
        #expect(try snapshot(backup) == before)
    }

    @Test("Existing corrupt or incompatible canonical backup is refused; a verified prior v14 copy allows retry",
          arguments: [false, true])
    func corruptCanonicalBackupThenValidRetry(wrongStamp: Bool) throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-wire-v15-canonical")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backupURL = url.appendingPathExtension("pre-v15-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [[Cell]]
        do {
            let sql = try #require(db.db)
            try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
            try OrdinaryWireLedgerSchema.dropForExplicitReset(on: sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>14")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(14,1704067200)")
            before = try snapshot(sql)
        }
        db.disconnectForReset()
        if wrongStamp {
            let otherURL = scratch.appendingPathComponent("incompatible-v15.sqlite")
            let other = DatabaseManager(preparingAt: otherURL)
            defer { other.disconnectForReset() }
            let sql = try #require(other.db)
            try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>15")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(15,1704067200)")
            #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 15)
            #expect(try MigrationBackupWriter.write(from: sql, at: otherURL, to: backupURL) == .published)
        } else {
            try Data("not a SQLite migration predecessor".utf8).write(to: backupURL)
        }
        let invalidBytes = try Data(contentsOf: backupURL)
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        do {
            let sql = try #require(db.db)
            #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 14)
            #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_wire_*'") as? Int64 == 0)
            #expect(try snapshot(sql) == before)
            #expect(try Data(contentsOf: backupURL) == invalidBytes)
            // Replace only the deliberately corrupt test fixture, then create a
            // legitimate predecessor representing an earlier migration attempt.
            try FileManager.default.removeItem(at: backupURL)
            #expect(try MigrationBackupWriter.write(from: sql, at: url, to: backupURL) == .published)
        }
        let validBackup = try Data(contentsOf: backupURL)
        db.disconnectForReset()
        db.reopenAfterReset()
        let receipt = try #require(db.startupReadReceipt)
        do {
            let sql = try #require(db.db)
            #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
            try OrdinaryWireLedgerSchema.verify(on: sql)
            #expect(try snapshot(sql) == before)
        }
        #expect(try Data(contentsOf: backupURL) == validBackup)
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(try #require(db.startupReadReceipt) != receipt)
        let reopened = try #require(db.db)
        try OrdinaryWireLedgerSchema.verify(on: reopened)
        #expect(try snapshot(reopened) == before)
        #expect(try Data(contentsOf: backupURL) == validBackup)
    }

    @Test("A stamped v15 file missing its entire ledger namespace is not silently healed")
    func missingStampedSchema() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-wire-v15-missing-namespace")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [[Cell]]
        do {
            let sql = try #require(db.db)
            before = try snapshot(sql)
            try OrdinaryCompactionArchiveSchema.dropForExplicitReset(on: sql)
            try OrdinaryWireLedgerSchema.dropForExplicitReset(on: sql)
            try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
            try ProjectRemoteTargetSchema.dropForExplicitReset(on: sql)
            try sql.run("DELETE FROM schema_version WHERE version>15")
            try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(15,1704067200)")
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == 15)
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_compaction_*'") as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_wire_*'") as? Int64 == 0)
        #expect(try snapshot(sql) == before)
    }

    @Test("Same trigger name with inert body fails startup and leaves old stored bytes untouched")
    func corruptFence() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-wire-corrupt-fence")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [[Cell]]
        do {
            let sql = try #require(db.db)
            before = try snapshot(sql)
            try sql.execute("""
                DROP TRIGGER ordinary_wire_assistant_write_fence;
                CREATE TRIGGER ordinary_wire_assistant_write_fence BEFORE UPDATE ON messages BEGIN SELECT 1; END;
                """)
            #expect(throws: OrdinaryWireLedgerError.invalidLedger) { try OrdinaryWireLedgerSchema.verify(on: sql) }
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let sql = try #require(db.db)
        #expect(try snapshot(sql) == before)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger") as? Int64 == 0)
    }

    @Test("A partial ledger schema is not silently completed around unverified rows")
    func partialSchema() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        try seed(db)
        let before = try snapshot(sql)
        try sql.execute("DROP TRIGGER ordinary_wire_part_delete_fence")
        #expect(throws: OrdinaryWireLedgerError.invalidLedger) { try OrdinaryWireLedgerSchema.ensure(on: sql) }
        #expect(try sql.scalar("SELECT name FROM sqlite_schema WHERE name='ordinary_wire_part_delete_fence'") == nil)
        #expect(try snapshot(sql) == before)
    }

    private func seed(_ db: DatabaseManager) throws {
        for key in ["a", "b"] {
            let root = "/synthetic/" + key
            try db.insertProject(id: "project-" + key, name: "Fixture " + key, path: root)
            try db.insertSession(id: "chat-" + key, projectId: "project-" + key, title: "Fixture chat", directory: root)
            try db.insertMessage(id: "human-" + key, sessionId: "chat-" + key, role: "user", content: "Existing " + key)
            try db.insertMessage(id: "assistant-" + key, sessionId: "chat-" + key, role: "assistant", content: "Existing reply " + key,
                                 reasoning: "Prior private reasoning")
            try db.insertMessagePart(id: "tool-" + key, messageId: "assistant-" + key, type: "tool_call",
                                     toolName: "old-tool", toolArgs: "{}", toolResult: key == "a" ? "" : nil,
                                     toolCallId: "call-" + key, sequenceOrder: 0)
        }
        let sql = try #require(db.db)
        try sql.run("UPDATE messages SET content=CAST(? AS TEXT) WHERE id='human-a'",
                    Blob(bytes: Array("Existing\0authored bytes".utf8)))
    }

    private func snapshot(_ connection: Connection) throws -> [[Cell]] {
        // All identities, rowids and stored columns. Additional text BLOB
        // projections witness embedded NUL bytes beyond SQLite C-strings.
        let queries = [
            "SELECT rowid,* FROM projects ORDER BY rowid",
            "SELECT rowid,* FROM sessions ORDER BY rowid",
            "SELECT rowid,*,CAST(content AS BLOB),CAST(reasoning AS BLOB),CAST(metadata AS BLOB) FROM messages ORDER BY rowid",
            "SELECT rowid,*,CAST(content AS BLOB),CAST(tool_args AS BLOB),CAST(tool_result AS BLOB) FROM message_parts ORDER BY rowid"
        ]
        var result = [[Cell]]()
        for query in queries {
            let rows = try SQLiteSafeQuery.rows(connection.prepare(query))
            for row in rows {
                result.append(try row.map { cell in
                    switch cell {
                    case nil: .null
                    case let value as Int64: .integer(value)
                    case let value as Double: .floating(value.bitPattern)
                    case let value as String: .text(Data(value.utf8))
                    case let value as Blob: .blob(Data(value.bytes))
                    default: throw FixtureFailure.unexpectedBinding
                    }
                })
            }
        }
        return result
    }
}
