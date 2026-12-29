import Foundation
import SQLite

/// Durable logical wire records. Assistant row protection is inactive until
/// a real ordinary capture has claimed that exact row. No legacy backfill.
enum OrdinaryWireLedgerSchema {
    private struct Object {
        let name: String
        let type: String
        let owner: String
    }

    // Fixed objects in the same order as the exact create SQL below.
    private static let objects = [
        Object(name: "ordinary_wire_ledger", type: "table", owner: "ordinary_wire_ledger"),
        Object(name: "ordinary_wire_one_current", type: "index", owner: "ordinary_wire_ledger"),
        Object(name: "ordinary_wire_session", type: "index", owner: "ordinary_wire_ledger"),
        Object(name: "ordinary_wire_write_permit", type: "table", owner: "ordinary_wire_write_permit"),
        Object(name: "ordinary_wire_assistant_write_fence", type: "trigger", owner: "messages"),
        Object(name: "ordinary_wire_part_insert_fence", type: "trigger", owner: "message_parts"),
        Object(name: "ordinary_wire_part_update_fence", type: "trigger", owner: "message_parts"),
        Object(name: "ordinary_wire_part_delete_fence", type: "trigger", owner: "message_parts"),
        Object(name: "ordinary_wire_delete_source", type: "trigger", owner: "messages")
    ]

    // SQLite stores this initial CREATE SQL verbatim except it removes
    // IF NOT EXISTS and the final semicolon. Verify the actual structure,
    // not merely its names or a successful SELECT on one table.
    private static let definitions = """
            CREATE TABLE IF NOT EXISTS ordinary_wire_ledger (
              assistant_id TEXT NOT NULL COLLATE BINARY,
              attempt_id TEXT NOT NULL COLLATE BINARY,
              session_id TEXT NOT NULL COLLATE BINARY,
              project_id TEXT NOT NULL COLLATE BINARY,
              directory TEXT NOT NULL COLLATE BINARY,
              user_id TEXT NOT NULL COLLATE BINARY,
              user_rowid INTEGER NOT NULL,
              assistant_rowid INTEGER NOT NULL,
              authored_hash BLOB NOT NULL,
              incarnation TEXT NOT NULL,
              writer_epoch TEXT NOT NULL,
              revision INTEGER NOT NULL CHECK(revision >= 0),
              body_revision INTEGER NOT NULL DEFAULT -1 CHECK(body_revision >= -1),
              is_current INTEGER NOT NULL CHECK(is_current IN (0,1)),
              state TEXT NOT NULL CHECK(state IN ('inFlight','completed','interrupted','failed')),
              payload BLOB NOT NULL,
              PRIMARY KEY(assistant_id, attempt_id)
            );
            CREATE UNIQUE INDEX IF NOT EXISTS ordinary_wire_one_current
              ON ordinary_wire_ledger(assistant_id) WHERE is_current=1;
            CREATE INDEX IF NOT EXISTS ordinary_wire_session
              ON ordinary_wire_ledger(session_id, assistant_id);
            CREATE TABLE IF NOT EXISTS ordinary_wire_write_permit (
              assistant_id TEXT PRIMARY KEY COLLATE BINARY,
              attempt_id TEXT NOT NULL COLLATE BINARY
            );
            CREATE TRIGGER IF NOT EXISTS ordinary_wire_assistant_write_fence
              BEFORE UPDATE ON messages
              WHEN EXISTS (
                SELECT 1 FROM ordinary_wire_ledger l
                WHERE l.assistant_id = OLD.id COLLATE BINARY AND l.is_current=1
                  AND l.assistant_rowid = OLD.rowid
                  AND NOT EXISTS (
                    SELECT 1 FROM ordinary_wire_write_permit p
                    WHERE p.assistant_id=l.assistant_id AND p.attempt_id=l.attempt_id
                  )
              )
              BEGIN SELECT RAISE(ABORT, 'ordinary assistant write requires current attempt'); END;
            CREATE TRIGGER IF NOT EXISTS ordinary_wire_part_insert_fence
              BEFORE INSERT ON message_parts
              WHEN EXISTS (
                SELECT 1 FROM ordinary_wire_ledger l WHERE l.assistant_id=NEW.message_id COLLATE BINARY
                  AND l.is_current=1 AND NOT EXISTS (
                    SELECT 1 FROM ordinary_wire_write_permit p
                    WHERE p.assistant_id=l.assistant_id AND p.attempt_id=l.attempt_id)
              )
              BEGIN SELECT RAISE(ABORT, 'ordinary assistant part requires current attempt'); END;
            CREATE TRIGGER IF NOT EXISTS ordinary_wire_part_update_fence
              BEFORE UPDATE ON message_parts
              WHEN EXISTS (
                SELECT 1 FROM ordinary_wire_ledger l
                WHERE (l.assistant_id=OLD.message_id COLLATE BINARY OR l.assistant_id=NEW.message_id COLLATE BINARY)
                  AND l.is_current=1 AND NOT EXISTS (
                    SELECT 1 FROM ordinary_wire_write_permit p
                    WHERE p.assistant_id=l.assistant_id AND p.attempt_id=l.attempt_id)
              )
              BEGIN SELECT RAISE(ABORT, 'ordinary assistant part requires current attempt'); END;
            CREATE TRIGGER IF NOT EXISTS ordinary_wire_part_delete_fence
              BEFORE DELETE ON message_parts
              WHEN EXISTS (
                SELECT 1 FROM ordinary_wire_ledger l WHERE l.assistant_id=OLD.message_id COLLATE BINARY
                  AND l.is_current=1 AND NOT EXISTS (
                    SELECT 1 FROM ordinary_wire_write_permit p
                    WHERE p.assistant_id=l.assistant_id AND p.attempt_id=l.attempt_id)
              )
              BEGIN SELECT RAISE(ABORT, 'ordinary assistant part requires current attempt'); END;
            CREATE TRIGGER IF NOT EXISTS ordinary_wire_delete_source
              BEFORE DELETE ON messages BEGIN
                DELETE FROM ordinary_wire_ledger
                  WHERE assistant_id=OLD.id COLLATE BINARY AND assistant_rowid=OLD.rowid;
              END;
            """

    /// - Input: Prepared SQLite connection.
    /// - Output: Complete verified v15 schema or explicit invalidLedger.
    /// - What: Atomically install only an empty namespace and refuse partial/colliding fences.
    /// - Dependencies: SQLite savepoint, verify.
    static func ensure(on db: Connection) throws {
        try db.savepoint("ordinary_wire_ledger_v15") {
            let existing = try installed(on: db)
            // Refuse a partially present or colliding schema. Never install
            // only missing fences around existing unauthenticated ledgers.
            guard existing.isEmpty || existing.count == objects.count
            else { throw OrdinaryWireLedgerError.invalidLedger }
            if existing.isEmpty { try db.execute(definitions) }
            try verify(on: db)
        }
    }

    /// - Input: Actual SQLite connection.
    /// - Output: Void on exact supported object definitions and empty permit state.
    /// - What: Reject missing/weakened same-name tables, indexes and triggers before a prepared receipt.
    /// - Dependencies: sqlite_schema, expectedDefinitions.
    static func verify(on db: Connection) throws {
        let rows = try installed(on: db)
        let statements = try expectedDefinitions()
        guard rows.count == objects.count else { throw OrdinaryWireLedgerError.invalidLedger }
        var observed = [String: [Binding?]]()
        for row in rows {
            guard row.count == 4, let name = row[0] as? String,
                  observed.updateValue(row, forKey: name) == nil else {
                throw OrdinaryWireLedgerError.invalidLedger
            }
        }
        for (object, expected) in zip(objects, statements) {
            guard let row = observed[object.name], row[1] as? String == object.type,
                  row[2] as? String == object.owner, let definition = row[3] as? String,
                  definition.utf8.elementsEqual(expected.utf8)
            else { throw OrdinaryWireLedgerError.invalidLedger }
        }
        // A permit must never survive the transaction that created it.
        // Both literal definitions and actual SQL access must work.
        guard try db.scalar("SELECT 1 FROM main.ordinary_wire_write_permit LIMIT 1") == nil
        else { throw OrdinaryWireLedgerError.invalidLedger }
        _ = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT assistant_id,attempt_id,session_id,project_id,directory,user_id,user_rowid,assistant_rowid,
                authored_hash,incarnation,writer_epoch,revision,body_revision,is_current,state,payload
            FROM main.ordinary_wire_ledger LIMIT 0
            """))
    }

    /// - Input: Exact immutable v15 DDL literals.
    /// - Output: A scalar read-only SQL query: 1 only for the exact v15 wire schema and empty permit.
    /// - What: Reuse the authoritative definitions when validating a pre-v16 backup on its no-follow C connection.
    /// - Dependencies: expectedDefinitions and SQLite BINARY comparison; no untrusted input.
    static func verifiedBackupSchemaSQL() throws -> String {
        let statements = try expectedDefinitions()
        let literal: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }
        let clauses = zip(objects, statements).map { object, sql in
            "(name=\(literal(object.name)) COLLATE BINARY AND type=\(literal(object.type)) COLLATE BINARY"
                + " AND tbl_name=\(literal(object.owner)) COLLATE BINARY AND sql=\(literal(sql)) COLLATE BINARY)"
        }.joined(separator: " OR ")
        return """
            SELECT CASE WHEN (SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'ordinary_wire_*')=\(objects.count)
              AND (SELECT COUNT(*) FROM main.sqlite_schema WHERE \(clauses))=\(objects.count)
              AND NOT EXISTS(SELECT 1 FROM main.ordinary_wire_write_permit LIMIT 1) THEN 1 ELSE 0 END
            """
    }

    /// - Input: SQLite connection.
    /// - Output: Fixed exact schema metadata rows.
    /// - What: Inspect only the nine supported table/index/trigger names.
    /// - Dependencies: SQLiteSafeQuery.
    private static func installed(on db: Connection) throws -> [[Binding?]] {
        try SQLiteSafeQuery.rows(db.prepare("""
            SELECT name,type,tbl_name,sql FROM main.sqlite_schema
            WHERE name IN ('ordinary_wire_ledger','ordinary_wire_one_current','ordinary_wire_session',
                'ordinary_wire_write_permit','ordinary_wire_assistant_write_fence',
                'ordinary_wire_part_insert_fence','ordinary_wire_part_update_fence',
                'ordinary_wire_part_delete_fence','ordinary_wire_delete_source')
            """))
    }

    /// - Input: Authoritative immutable DDL literal.
    /// - Output: Exact SQLite-stored CREATE definitions without the normalized creation syntax.
    /// - What: Compare literal object bodies, not only names.
    /// - Dependencies: definitions, String UTF-8.
    private static func expectedDefinitions() throws -> [String] {
        // DDL statements begin only at the first non-indented CREATE in
        // the known multiline literal; internal trigger semicolons remain.
        var statements = [[String]]()
        for line in definitions.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("CREATE ") { statements.append([line]) }
            else if !statements.isEmpty { statements[statements.count - 1].append(line) }
        }
        guard statements.count == objects.count else { throw OrdinaryWireLedgerError.invalidLedger }
        return try zip(objects, statements).map { object, lines in
            var definition = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range = definition.range(of: " IF NOT EXISTS "), definition.last == ";"
            else { throw OrdinaryWireLedgerError.invalidLedger }
            definition.replaceSubrange(range, with: " ")
            definition.removeLast()
            let prefix = object.type == "index" && object.name == "ordinary_wire_one_current"
                ? "CREATE UNIQUE INDEX " : "CREATE \(object.type.uppercased()) "
            guard definition.hasPrefix(prefix + object.name + " ") || definition.hasPrefix(prefix + object.name + "\n")
            else { throw OrdinaryWireLedgerError.invalidLedger }
            return definition
        }
    }

    /// - Input: Connection used for explicit full database reset.
    /// - Output: Drop only ordinary wire-specific schema objects.
    /// - What: Never remove ledger schema during routine cache or history operations.
    /// - Dependencies: SQLite DDL.
    static func dropForExplicitReset(on db: Connection) throws {
        try db.execute("""
            DROP TRIGGER IF EXISTS ordinary_wire_assistant_write_fence;
            DROP TRIGGER IF EXISTS ordinary_wire_delete_source;
            DROP TRIGGER IF EXISTS ordinary_wire_part_insert_fence;
            DROP TRIGGER IF EXISTS ordinary_wire_part_update_fence;
            DROP TRIGGER IF EXISTS ordinary_wire_part_delete_fence;
            DROP TABLE IF EXISTS ordinary_wire_write_permit;
            DROP TABLE IF EXISTS ordinary_wire_ledger;
            """)
    }
}
