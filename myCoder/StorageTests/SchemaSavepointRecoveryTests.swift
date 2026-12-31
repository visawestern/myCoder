import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage

@Suite("Failed schema savepoints remain balanced on their actual SQLite connection")
struct SchemaSavepointRecoveryTests {
    private enum ProbeFailure: Error, Equatable {
        case expected
    }

    /// - Input: private empty SQLite fixture.
    /// - Output: actual partial shelf refusal and a usable subsequent transaction.
    /// - What: the existing shelf state is unchanged; refusal does not leave a savepoint open.
    /// - Dependencies: VersionedSkillShelfSchema, SQLite.
    @Test("Partial shelf namespace refuses without retaining its SQLite transaction")
    func shelfRefusal() throws {
        let sql = try makeHistory()
        try VersionedSkillShelfSchema.ensure(on: sql)
        let snapshot = try #require(try VersionedSkillShelfSchema.read(on: sql))
        try sql.execute("DROP TABLE versioned_skill_shelf_hidden")
        #expect(sqlite3_get_autocommit(sql.handle) != 0)
        #expect(throws: VersionedSkillShelfError.unavailable) {
            try VersionedSkillShelfSchema.ensure(on: sql)
        }
        #expect(try VersionedSkillShelfSchema.read(on: sql) == snapshot)
        #expect(try sql.scalar("SELECT name FROM sqlite_schema WHERE name='versioned_skill_shelf_hidden'") == nil)
        try expectWritable(sql)
    }

    /// - Input: private history fixture with a real wire schema.
    /// - Output: unchanged partial wire namespace and a usable subsequent transaction.
    /// - What: refuses missing fences rather than silently healing them or poisoning the connection.
    /// - Dependencies: OrdinaryWireLedgerSchema, SQLite.
    @Test("Partial ordinary wire namespace refuses without retaining its SQLite transaction")
    func wireRefusal() throws {
        let sql = try makeHistory()
        try OrdinaryWireLedgerSchema.ensure(on: sql)
        try sql.execute("DROP TRIGGER ordinary_wire_part_delete_fence")
        let count = try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_wire_*'") as? Int64
        #expect(count == 8)
        #expect(sqlite3_get_autocommit(sql.handle) != 0)
        #expect(throws: OrdinaryWireLedgerError.invalidLedger) {
            try OrdinaryWireLedgerSchema.ensure(on: sql)
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_wire_*'") as? Int64 == count)
        #expect(try sql.scalar("SELECT name FROM sqlite_schema WHERE name='ordinary_wire_part_delete_fence'") == nil)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger") as? Int64 == 0)
        try expectWritable(sql)
    }

    /// - Input: private history fixture with real wire and compaction archive schemas.
    /// - Output: unchanged partial archive and intact wire before a subsequent write.
    /// - What: archive refusal does not leave a checkpoint open on the shared connection.
    /// - Dependencies: OrdinaryCompactionArchiveSchema, OrdinaryWireLedgerSchema.
    @Test("Partial ordinary archive namespace refuses without retaining its SQLite transaction")
    func archiveRefusal() throws {
        let sql = try makeHistory()
        try OrdinaryWireLedgerSchema.ensure(on: sql)
        try OrdinaryCompactionArchiveSchema.ensure(on: sql)
        try sql.execute("DROP TRIGGER ordinary_compaction_archive_delete_source")
        #expect(sqlite3_get_autocommit(sql.handle) != 0)
        #expect(throws: OrdinaryCompactionJournalError.invalidSchema) {
            try OrdinaryCompactionArchiveSchema.ensure(on: sql)
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE name GLOB 'ordinary_compaction_*'") as? Int64 == 3)
        #expect(try sql.scalar("SELECT name FROM sqlite_schema WHERE name='ordinary_compaction_archive_delete_source'") == nil)
        #expect(try sql.scalar("SELECT COUNT(*) FROM ordinary_compaction_archive") as? Int64 == 0)
        try OrdinaryWireLedgerSchema.verify(on: sql)
        try expectWritable(sql)
    }

    /// - Input: private empty history fixture.
    /// - Output: outer writes committed and inner failed changes fully reverted.
    /// - What: failing and successful nested named savepoints release only their own frame.
    /// - Dependencies: SQLite.Connection.savepoint and transaction.
    @Test("Nested failure removes its quoted-name frame without disturbing successful outer writes")
    func nestedBodyFailure() throws {
        let sql = try makeHistory()
        try sql.transaction(.immediate) {
            try sql.run("UPDATE messages SET content='outer' WHERE id='u'")
            #expect(throws: ProbeFailure.expected) {
                try sql.savepoint("inner'frame") {
                    try sql.run("UPDATE messages SET content='inner' WHERE id='u'")
                    try sql.execute("CREATE TABLE inner_only(value TEXT)")
                    throw ProbeFailure.expected
                }
            }
            #expect(sqlite3_get_autocommit(sql.handle) == 0)
            #expect(try sql.scalar("SELECT content FROM messages WHERE id='u'") as? String == "outer")
            #expect(try sql.scalar("SELECT name FROM sqlite_schema WHERE name='inner_only'") == nil)
            #expect(throws: SQLite.Result.self) {
                try sql.run("ROLLBACK TO SAVEPOINT 'inner''frame'")
            }
            try sql.savepoint("successful_frame") {
                try sql.run("UPDATE messages SET content='committed' WHERE id='u'")
            }
            #expect(throws: SQLite.Result.self) {
                try sql.run("ROLLBACK TO SAVEPOINT 'successful_frame'")
            }
        }
        #expect(sqlite3_get_autocommit(sql.handle) != 0)
        #expect(try sql.scalar("SELECT content FROM messages WHERE id='u'") as? String == "committed")
    }

    /// - Input: private foreign-key-enforced database with a deferred child constraint.
    /// - Output: constraint failure when releasing an outermost savepoint; all changes discarded.
    /// - What: even a commit-time failure removes the frame and leaves later transactions usable.
    /// - Dependencies: SQLite deferred foreign keys and savepoint.
    @Test("Deferred constraint failure during RELEASE rolls back and releases the outermost frame")
    func releaseFailure() throws {
        let sql = try makeHistory()
        try sql.execute("""
            PRAGMA foreign_keys=ON;
            CREATE TABLE parent(id INTEGER PRIMARY KEY);
            CREATE TABLE child(id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED);
            """)
        #expect(try sql.scalar("PRAGMA foreign_keys") as? Int64 == 1)
        var bodyCompleted = false
        #expect(throws: SQLite.Result.self) {
            try sql.savepoint("lease_fixture") {
                try sql.run("INSERT INTO child VALUES(1,99)")
                try sql.run("UPDATE messages SET content='must roll back' WHERE id='u'")
                bodyCompleted = true
            }
        }
        #expect(bodyCompleted)
        #expect(try sql.scalar("SELECT COUNT(*) FROM child") as? Int64 == 0)
        try expectWritable(sql)
        try sql.transaction(.immediate) {
            try sql.run("INSERT INTO parent VALUES(99)")
            try sql.run("INSERT INTO child VALUES(1,99)")
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM child") as? Int64 == 1)
    }

    /// - Input: a private database with a committed unique row.
    /// - Output: SQLite auto-rollback constraint error and preserved committed row.
    /// - What: a vanished savepoint must not replace the real constraint failure with a cleanup error.
    /// - Dependencies: SQLite OR ROLLBACK conflict algorithm.
    @Test("SQLite auto-rollback preserves the original constraint result")
    func automaticRollback() throws {
        let sql = try makeHistory()
        var failureCode: Int32?
        do {
            try sql.savepoint("constraint_failure") {
                try sql.run("UPDATE messages SET content='must roll back' WHERE id='u'")
                try sql.run("INSERT OR ROLLBACK INTO messages(id,session_id,created_at,content) VALUES('u','s',1,'duplicate')")
            }
        } catch SQLite.Result.error(_, let code, _) {
            failureCode = code
        }
        #expect(failureCode == SQLITE_CONSTRAINT)
        try expectWritable(sql)
    }

    /// - Input: none; this fixture never opens a user database.
    /// - Output: owned in-memory history tables and a committed seed message.
    /// - What: real schema definitions can prepare/verify against existing messages and parts.
    /// - Dependencies: SQLite.
    private func makeHistory() throws -> Connection {
        let sql = try Connection(.inMemory)
        try sql.execute("""
            CREATE TABLE messages(id TEXT PRIMARY KEY NOT NULL, session_id TEXT NOT NULL, created_at INTEGER NOT NULL, content TEXT NOT NULL);
            CREATE TABLE message_parts(id TEXT PRIMARY KEY NOT NULL, message_id TEXT NOT NULL);
            INSERT INTO messages(id,session_id,created_at,content) VALUES('u','s',1,'committed before');
            """)
        return sql
    }

    /// - Input: the same fixture connection after an expected failed savepoint.
    /// - Output: unchanged seed and a newly committed write, with autocommit restored.
    /// - What: exercises real usable transactions, not merely exception or source matching.
    /// - Dependencies: SQLite autocommit and transaction.
    private func expectWritable(_ sql: Connection) throws {
        #expect(sqlite3_get_autocommit(sql.handle) != 0)
        #expect(try sql.scalar("SELECT content FROM messages WHERE id='u'") as? String == "committed before")
        try sql.transaction(.immediate) {
            try sql.run("UPDATE messages SET content='committed after' WHERE id='u'")
        }
        #expect(sqlite3_get_autocommit(sql.handle) != 0)
        #expect(try sql.scalar("SELECT content FROM messages WHERE id='u'") as? String == "committed after")
    }
}
