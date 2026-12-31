import Foundation
import SQLite

/// Additive v16 journal. Never updates or deletes original history or grants
/// execution rights. Explicit owner deletion removes the archive; deleting an
/// earlier source removes summarized content without releasing the consumed attempt.
enum OrdinaryCompactionArchiveSchema {
    private static let names = ["ordinary_compaction_archive", "ordinary_compaction_archive_owner",
                                "ordinary_compaction_archive_delete_source", "ordinary_compaction_archive_delete_prior"]
    private static let types = ["table", "index", "trigger", "trigger"]
    private static let owners = ["ordinary_compaction_archive", "ordinary_compaction_archive", "ordinary_wire_ledger", "messages"]
    private static let definitions = """
        CREATE TABLE IF NOT EXISTS ordinary_compaction_archive (
          id TEXT PRIMARY KEY NOT NULL COLLATE BINARY,
          assistant_id TEXT NOT NULL COLLATE BINARY,
          attempt_id TEXT NOT NULL COLLATE BINARY,
          session_id TEXT NOT NULL COLLATE BINARY,
          project_id TEXT NOT NULL COLLATE BINARY,
          directory TEXT NOT NULL COLLATE BINARY,
          user_rowid INTEGER NOT NULL,
          assistant_rowid INTEGER NOT NULL,
          authored_hash BLOB NOT NULL CHECK(length(authored_hash)=32),
          incarnation TEXT NOT NULL COLLATE BINARY,
          writer_epoch TEXT NOT NULL COLLATE BINARY,
          source_revision INTEGER NOT NULL CHECK(source_revision>=0),
          logical_request TEXT NOT NULL COLLATE BINARY,
          source_payload BLOB NOT NULL CHECK(typeof(source_payload)='blob' AND length(source_payload) BETWEEN 1 AND 4194304),
          summary_command TEXT NOT NULL COLLATE BINARY,
          summary_digest BLOB NOT NULL CHECK(length(summary_digest)=32),
          summary_bytes INTEGER NOT NULL CHECK(summary_bytes>0),
          state TEXT NOT NULL CHECK(state IN ('reserved','accepted','abandoned')),
          replacement_payload BLOB CHECK(replacement_payload IS NULL OR (typeof(replacement_payload)='blob' AND length(replacement_payload) BETWEEN 1 AND 4194304)),
          accepted_response BLOB CHECK(accepted_response IS NULL OR (typeof(accepted_response)='blob' AND length(accepted_response) BETWEEN 1 AND 16384)),
          CHECK((state='accepted')=(replacement_payload IS NOT NULL)),
          CHECK((state='accepted')=(accepted_response IS NOT NULL)),
          UNIQUE(assistant_id,attempt_id),
          UNIQUE(session_id,logical_request),
          FOREIGN KEY(assistant_id,attempt_id) REFERENCES ordinary_wire_ledger(assistant_id,attempt_id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS ordinary_compaction_archive_owner
          ON ordinary_compaction_archive(session_id,project_id,directory,state,user_rowid);
        CREATE TRIGGER IF NOT EXISTS ordinary_compaction_archive_delete_source
          AFTER DELETE ON ordinary_wire_ledger BEGIN
            DELETE FROM ordinary_compaction_archive
              WHERE assistant_id=OLD.assistant_id COLLATE BINARY AND attempt_id=OLD.attempt_id COLLATE BINARY;
          END;
        CREATE TRIGGER IF NOT EXISTS ordinary_compaction_archive_delete_prior
          BEFORE DELETE ON messages BEGIN
            UPDATE ordinary_compaction_archive SET state='abandoned',replacement_payload=NULL,accepted_response=NULL
            WHERE session_id=OLD.session_id COLLATE BINARY AND state IN ('reserved','accepted')
              AND EXISTS(SELECT 1 FROM messages u WHERE u.rowid=ordinary_compaction_archive.user_rowid
                AND u.session_id=OLD.session_id COLLATE BINARY
                AND (OLD.created_at<u.created_at OR (OLD.created_at=u.created_at AND OLD.rowid<=u.rowid)));
          END;
        """

    /// - Input: Prepared SQLite connection.
    /// - Output: Complete verified v16 journal schema, or explicit failure.
    /// - What: Install only into an empty namespace atomically; refuse partially present structures.
    /// - Dependencies: SQLite savepoint, verify.
    static func ensure(on db: Connection) throws {
        try db.savepoint("ordinary_compaction_archive_v16") {
            let count = try installed(on: db).count
            guard count == 0 || count == names.count else { throw OrdinaryCompactionJournalError.invalidSchema }
            if count == 0 { try db.execute(definitions) }
            try verify(on: db)
        }
    }

    /// - Input: Actual SQLite connection.
    /// - Output: Void on exact literal table/index/trigger match, otherwise throws.
    /// - What: Reject missing or inert same-name schema objects before preparing an owner receipt.
    /// - Dependencies: sqlite_schema, installed.
    static func verify(on db: Connection) throws {
        let rows = try installed(on: db)
        let statements = try expectedDefinitions()
        guard rows.count == names.count else { throw OrdinaryCompactionJournalError.invalidSchema }
        for i in names.indices {
            guard let row = rows.first(where: { $0.count == 4 && $0[0] as? String == names[i] }),
                  row[1] as? String == types[i], row[2] as? String == owners[i],
                  let actual = row[3] as? String, actual.utf8.elementsEqual(statements[i].utf8)
            else { throw OrdinaryCompactionJournalError.invalidSchema }
        }
        _ = try SQLiteSafeQuery.rows(db.prepare("SELECT id,source_payload,replacement_payload,accepted_response FROM main.ordinary_compaction_archive LIMIT 0"))
    }

    /// - Input: immutable archive schema definitions.
    /// - Output: exact SQLite-stored object definitions.
    /// - What: share one authoritative comparison between startup and offline backup validation.
    /// - Dependencies: archive DDL literal and exact creation syntax.
    private static func expectedDefinitions() throws -> [String] {
        var statements = [[String]]()
        for line in definitions.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("CREATE ") { statements.append([line]) }
            else if !statements.isEmpty { statements[statements.count - 1].append(line) }
        }
        guard statements.count == names.count else { throw OrdinaryCompactionJournalError.invalidSchema }
        return try statements.map { lines in
            var expected = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let strip = expected.range(of: " IF NOT EXISTS "), expected.last == ";" else {
                throw OrdinaryCompactionJournalError.invalidSchema
            }
            expected.replaceSubrange(strip, with: " ")
            expected.removeLast()
            return expected
        }
    }

    /// - Input: authoritative archive definitions only, never database or user text.
    /// - Output: a bounded read-only SQLite scalar assertion of all exact schema objects.
    /// - What: verify the v16 archive on an already open no-follow backup connection.
    /// - Dependencies: expectedDefinitions and static SQL literal escaping.
    static func verifiedBackupSchemaSQL() throws -> String {
        let statements = try expectedDefinitions()
        let literal: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }
        let clauses = names.indices.map { i in
            "(name=\(literal(names[i])) COLLATE BINARY AND type=\(literal(types[i])) COLLATE BINARY"
                + " AND tbl_name=\(literal(owners[i])) COLLATE BINARY AND sql=\(literal(statements[i])) COLLATE BINARY)"
        }.joined(separator: " OR ")
        return """
            SELECT CASE WHEN (SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'ordinary_compaction_*')=\(names.count)
              AND (SELECT COUNT(*) FROM main.sqlite_schema WHERE \(clauses))=\(names.count) THEN 1 ELSE 0 END
            """
    }

    /// - Input: Connection used for the explicitly authorized database reset.
    /// - Output: Journal objects removed in safe dependency order.
    /// - What: Only the explicit full reset removes this new schema.
    /// - Dependencies: SQLite DDL.
    static func dropForExplicitReset(on db: Connection) throws {
        try db.execute("""
            DROP TRIGGER IF EXISTS ordinary_compaction_archive_delete_prior;
            DROP TRIGGER IF EXISTS ordinary_compaction_archive_delete_source;
            DROP TABLE IF EXISTS ordinary_compaction_archive;
            """)
    }

    /// - Input: SQLite connection.
    /// - Output: Existing metadata records for the fixed four object names.
    /// - What: Inspect only the exact supported schema names.
    /// - Dependencies: SQLiteSafeQuery.
    private static func installed(on db: Connection) throws -> [[Binding?]] {
        try SQLiteSafeQuery.rows(db.prepare("""
            SELECT name,type,tbl_name,sql FROM main.sqlite_schema
            WHERE name GLOB 'ordinary_compaction_*'
            """))
    }
}
