import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Passive remote target v17 additive migration", .serialized)
struct ProjectRemoteTargetMigrationTests {
    private typealias Schema = ProjectRemoteTargetSchema

    @Test("Fresh prepared schema is empty; no Git remote becomes a target")
    func fresh() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        #expect(db.startupReadReceipt != nil)
        #expect(try version(sql) == Int64(DatabaseManager.schemaVersion))
        try seed(db)
        #expect(try namespaceRows(sql) == 9)
        #expect(try sql.scalar("SELECT COUNT(*) FROM project_remote_target") as? Int64 == 0)
        #expect(try Schema.verifiedStamp(on: sql).ownerRevision == 1)
        try DatabaseStartupReadVerification.verify(sql, schemaVersion: DatabaseManager.schemaVersion)
    }

    @Test("Actual isolated v16 migrates with verified v16 backup; raw history and Git remote unchanged")
    func migrateV16() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-v16")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backup = url.appendingPathExtension("pre-v17-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let before = try downgrade(db)
        db.disconnectForReset()
        db.reopenAfterReset()
        try assertSuccess(db, backup: backup, before: before)
        let bytes = try Data(contentsOf: backup)
        db.disconnectForReset()
        db.reopenAfterReset()
        try assertSuccess(db, backup: backup, before: before)
        #expect(try Data(contentsOf: backup) == bytes)
    }

    @Test("Invalid canonical predecessor backup cannot install or stamp v17; corrected backup permits retry")
    func invalidBackupThenRetry() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-invalid-backup")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backup = url.appendingPathExtension("pre-v17-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let before = try downgrade(db)
        db.disconnectForReset()
        let sentinel = Data("synthetic invalid predecessor".utf8)
        try sentinel.write(to: backup)
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        do {
            let sql = try #require(db.db)
            try assertV16(sql, before: before)
            #expect(try Data(contentsOf: backup) == sentinel)
            // Replace only the deliberate private fixture.
            try FileManager.default.removeItem(at: backup)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        try assertSuccess(db, backup: backup, before: before)
    }

    @Test("V16 stamp with inert archive or a newer backup cannot authorize the new namespace")
    func incompatibleBackup() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-v16-proof")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backup = url.appendingPathExtension("pre-v17-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let before = try downgrade(db)
        db.disconnectForReset()
        for newer in [true, false] {
            let otherURL = scratch.appendingPathComponent("other-\(newer).sqlite")
            let other = DatabaseManager(preparingAt: otherURL)
            defer { other.disconnectForReset() }
            if !newer {
                _ = try downgrade(other)
                let sql = try #require(other.db)
                try sql.execute("""
                    DROP TRIGGER ordinary_compaction_archive_delete_source;
                    CREATE TRIGGER ordinary_compaction_archive_delete_source AFTER DELETE ON ordinary_wire_ledger
                    BEGIN SELECT 1; END;
                    """)
            }
            let source = try #require(other.db)
            #expect(try MigrationBackupWriter.write(from: source, at: otherURL, to: backup) == .published)
            let original = try Data(contentsOf: backup)
            db.reopenAfterReset()
            #expect(db.startupReadReceipt == nil)
            try assertV16(try #require(db.db), before: before)
            #expect(try Data(contentsOf: backup) == original)
            db.disconnectForReset()
            try FileManager.default.removeItem(at: backup)
        }
    }

    @Test("V17 DDL and version stamp rollback together if version insertion fails")
    func stampFailureIsAtomic() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-stamp-rollback")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backup = url.appendingPathExtension("pre-v17-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let before = try downgrade(db)
        do {
            let sql = try #require(db.db)
            try sql.execute("""
                CREATE TRIGGER synthetic_reject_v17 BEFORE INSERT ON schema_version WHEN NEW.version=17
                BEGIN SELECT RAISE(ABORT,'synthetic stamp refusal'); END;
                """)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let saved = try Data(contentsOf: backup)
        do {
            let sql = try #require(db.db)
            try assertV16(sql, before: before)
            try sql.execute("DROP TRIGGER synthetic_reject_v17")
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        try assertSuccess(db, backup: backup, before: before)
        #expect(try Data(contentsOf: backup) == saved)
    }

    @Test("Stamped v16 with misplaced target registry is not adopted or repaired")
    func refusesUnstampedRegistry() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-misplaced")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let before = try downgrade(db)
        let epoch: UUID
        do {
            let sql = try #require(db.db)
            try Schema.ensure(on: sql)
            epoch = try Schema.verify(on: sql)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let sql = try #require(db.db)
        #expect(try version(sql) == 16)
        #expect(try Schema.verify(on: sql) == epoch)
        #expect(try raw(sql) == before)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("pre-v17-backup").path))
    }

    @Test("Stamped v17 missing an owner fence cannot receive a prepared receipt or heal itself")
    func refusesMissingV17Fence() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-v17-missing")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager(preparingAt: scratch.appendingPathComponent("only-synthetic.sqlite"))
        defer { db.disconnectForReset() }
        try seed(db)
        let before: [Data]
        do {
            let sql = try #require(db.db)
            before = try raw(sql)
            try sql.execute("DROP TRIGGER project_remote_target_project_update")
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let sql = try #require(db.db)
        #expect(try version(sql) == Int64(DatabaseManager.schemaVersion))
        #expect(try namespaceRows(sql) == 8)
        #expect(try raw(sql) == before)
    }

    @Test("Missing v16 archive refuses before target backup or installation")
    func damagedSourceRefuses() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-v16-damaged")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let before = try downgrade(db)
        do {
            let sql = try #require(db.db)
            try sql.execute("DROP TRIGGER ordinary_compaction_archive_delete_source")
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let sql = try #require(db.db)
        #expect(try version(sql) == 16)
        #expect(try namespaceRows(sql) == 0)
        #expect(try raw(sql) == before)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("pre-v17-backup").path))
    }

    @Test("A valid older pre-v17 snapshot is preserved; migration retains current source bytes, not the first backup's history")
    func retainedFirstBackupIsNotCurrentSnapshot() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-first-backup")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backup = url.appendingPathExtension("pre-v17-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let first = try downgrade(db)
        let backupBytes: Data
        let current: [Data]
        do {
            let sql = try #require(db.db)
            try #require(try MigrationBackupWriter.write(from: sql, at: url, to: backup) == .published)
            backupBytes = try Data(contentsOf: backup)
            try sql.run("UPDATE messages SET content=CAST(? AS TEXT) WHERE id='human'",
                        Blob(bytes: Array("later\u{0}source".utf8)))
            try sql.run("UPDATE projects SET git_remote=? WHERE stable_id=?", "ssh://later.invalid/project",
                        "synthetic-v17-stable")
            current = try raw(sql)
            try #require(first != current)
            try assertV16(sql, before: current)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        // Characterization of the existing first-snapshot contract. Reuse is
        // structural verification, never a claim that this backup contains B.
        try #require(db.startupReadReceipt != nil)
        let sql = try #require(db.db)
        #expect(try version(sql) == Int64(DatabaseManager.schemaVersion))
        #expect(try namespaceRows(sql) == 9)
        try DatabaseStartupReadVerification.verify(sql, schemaVersion: DatabaseManager.schemaVersion)
        #expect(try sql.scalar("SELECT COUNT(*) FROM project_remote_target") as? Int64 == 0)
        #expect(try raw(sql) == current)
        #expect(try Data(contentsOf: backup) == backupBytes)
        let previous = try Connection(backup.path, readonly: true)
        try assertV16(previous, before: first)
        #expect(try raw(previous) != current)
    }

    @Test("Characterization: malformed earlier shelf never receives a prepared receipt, even if v17 additive stamping succeeds")
    func earlierMalformedShelfHasNoPreparedAuthority() throws {
        let scratch = try TestDatabaseScratch.directory("remote-target-older-shelf-damaged")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("only-synthetic.sqlite")
        let backup = url.appendingPathExtension("pre-v17-backup")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let before = try downgrade(db)
        let oldGeneration = try #require(db.startupReadReceipt)
        do {
            let sql = try #require(db.db)
            try sql.execute("DROP TABLE versioned_skill_shelf_hidden")
            #expect(throws: (any Error).self) { try VersionedSkillShelfSchema.verify(on: sql) }
            try assertV16(sql, before: before)
        }
        db.disconnectForReset()
        db.reopenAfterReset()
        #expect(db.startupReadReceipt == nil)
        let sql = try #require(db.db)
        // Current v17 prerequisite checks v15/v16, not all older stores. This
        // characterization is not an endorsement of claiming full predecessor
        // validity. If the migration contract is deliberately tightened later,
        // v18 now refuses this damaged v17 predecessor before its own installation.
        #expect(try version(sql) == 17)
        #expect(try namespaceRows(sql) == 9)
        try RoutedSessionIncarnationSchema.requireUninstalled(on: sql)
        _ = try Schema.verify(on: sql)
        #expect(throws: (any Error).self) {
            try DatabaseStartupReadVerification.verify(sql, schemaVersion: 17)
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name='versioned_skill_shelf_hidden'") as? Int64 == 0)
        #expect(try raw(sql) == before)
        #expect(throws: ProjectRemoteTargetRegistryFailure.stale) {
            _ = try db.captureProjectRemoteTargetRegistry(registeredRoot: "/synthetic/v17", expectedGeneration: oldGeneration)
        }
        let previous = try Connection(backup.path, readonly: true)
        try assertV16(previous, before: before)
        #expect(throws: (any Error).self) { try VersionedSkillShelfSchema.verify(on: previous) }
    }

    private func seed(_ db: DatabaseManager) throws {
        let path = "/synthetic/v17"
        try db.insertProject(id: path, name: "Fixture", path: path, gitRemote: "ssh://unverified.example/project",
                             stableId: "synthetic-v17-stable")
        try db.insertSession(id: "chat", projectId: path, title: "Fixture", directory: path)
        try db.insertMessage(id: "human", sessionId: "chat", role: "user", content: "Fixture")
        let sql = try #require(db.db)
        try sql.run("UPDATE messages SET content=CAST(? AS TEXT) WHERE id='human'",
                    Blob(bytes: Array("raw\u{0}bytes".utf8)))
    }

    private func downgrade(_ db: DatabaseManager) throws -> [Data] {
        try seed(db)
        let sql = try #require(db.db)
        try RoutedSessionIncarnationSchema.dropForExplicitReset(on: sql)
        try Schema.dropForExplicitReset(on: sql)
        try sql.run("DELETE FROM schema_version WHERE version>16")
        try sql.run("INSERT OR IGNORE INTO schema_version(version,migrated_at) VALUES(16,1704067200)")
        let before = try raw(sql)
        try assertV16(sql, before: before)
        return before
    }

    private func version(_ db: Connection) throws -> Int64? {
        try db.scalar("SELECT MAX(version) FROM schema_version") as? Int64
    }

    private func namespaceRows(_ db: Connection) throws -> Int64? {
        try db.scalar("SELECT COUNT(*) FROM main.sqlite_schema WHERE name='project_remote_target' OR name GLOB 'project_remote_target_*'") as? Int64
    }

    private func raw(_ db: Connection) throws -> [Data] {
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT CAST(projects.git_remote AS BLOB),CAST(projects.path AS BLOB),CAST(projects.stable_id AS BLOB),
              CAST(messages.content AS BLOB) FROM projects JOIN sessions ON sessions.project_id=projects.id
              JOIN messages ON messages.session_id=sessions.id WHERE messages.id='human'
            """))
        let row = try #require(rows.first)
        #expect(rows.count == 1 && row.count == 4)
        return try row.map { value in
            let blob = try #require(value as? Blob)
            return Data(blob.bytes)
        }
    }

    private func assertV16(_ db: Connection, before: [Data]) throws {
        #expect(try version(db) == 16)
        #expect(try namespaceRows(db) == 0)
        try OrdinaryWireLedgerSchema.verify(on: db)
        try OrdinaryCompactionArchiveSchema.verify(on: db)
        #expect(try raw(db) == before)
    }

    private func assertSuccess(_ db: DatabaseManager, backup: URL, before: [Data]) throws {
        #expect(db.startupReadReceipt != nil)
        let sql = try #require(db.db)
        #expect(try version(sql) == Int64(DatabaseManager.schemaVersion))
        try DatabaseStartupReadVerification.verify(sql, schemaVersion: DatabaseManager.schemaVersion)
        #expect(try sql.scalar("SELECT COUNT(*) FROM project_remote_target") as? Int64 == 0)
        #expect(try raw(sql) == before)
        let previous = try Connection(backup.path, readonly: true)
        try assertV16(previous, before: before)
    }
}
