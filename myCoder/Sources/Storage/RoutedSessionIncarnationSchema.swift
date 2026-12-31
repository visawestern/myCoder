import Foundation
import SQLite

/// Persistent denial-only session incarnation. Its explicit AUTOINCREMENT primary
/// key survives VACUUM and cannot be reused by ordinary insertion after deletion.
/// A verified full database reset separately retires the startup generation.
enum RoutedSessionIncarnationSchema {
    enum Failure: Error { case invalidSchema }

    private struct Definition {
        let name: String
        let type: String
        let owner: String
        let sql: String
    }

    private static let definitions: [Definition] = [
        .init(name: "routed_session_incarnation", type: "table", owner: "routed_session_incarnation", sql: """
            CREATE TABLE routed_session_incarnation (
              incarnation INTEGER PRIMARY KEY AUTOINCREMENT CHECK(incarnation>0),
              session_id BLOB NOT NULL UNIQUE CHECK(typeof(session_id)='blob'
                AND length(session_id) BETWEEN 1 AND 4096 AND instr(session_id,x'00')=0)
            )
            """),
        .init(name: "routed_session_incarnation_insert", type: "trigger", owner: "sessions", sql: """
            CREATE TRIGGER routed_session_incarnation_insert
              AFTER INSERT ON sessions BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id=CAST(NEW.id AS BLOB);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(NEW.id AS BLOB) WHERE typeof(NEW.id)='text'
                    AND length(CAST(NEW.id AS BLOB)) BETWEEN 1 AND 4096 AND instr(CAST(NEW.id AS BLOB),x'00')=0;
              END
            """),
        .init(name: "routed_session_incarnation_delete", type: "trigger", owner: "sessions", sql: """
            CREATE TRIGGER routed_session_incarnation_delete
              AFTER DELETE ON sessions BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id=CAST(OLD.id AS BLOB);
              END
            """),
        .init(name: "routed_session_incarnation_update", type: "trigger", owner: "sessions", sql: """
            CREATE TRIGGER routed_session_incarnation_update
              AFTER UPDATE OF id,project_id,directory,created_at,is_archived,parent_session_id,subagent_status ON sessions
              WHEN CAST(OLD.id AS BLOB) IS NOT CAST(NEW.id AS BLOB)
                OR CAST(OLD.project_id AS BLOB) IS NOT CAST(NEW.project_id AS BLOB)
                OR CAST(OLD.directory AS BLOB) IS NOT CAST(NEW.directory AS BLOB)
                OR OLD.created_at IS NOT NEW.created_at OR OLD.is_archived IS NOT NEW.is_archived
                OR CAST(OLD.parent_session_id AS BLOB) IS NOT CAST(NEW.parent_session_id AS BLOB)
                OR CAST(OLD.subagent_status AS BLOB) IS NOT CAST(NEW.subagent_status AS BLOB)
              BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id=CAST(OLD.id AS BLOB)
                  OR session_id=CAST(NEW.id AS BLOB);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(NEW.id AS BLOB) WHERE typeof(NEW.id)='text'
                    AND length(CAST(NEW.id AS BLOB)) BETWEEN 1 AND 4096 AND instr(CAST(NEW.id AS BLOB),x'00')=0;
              END
            """),
        .init(name: "routed_session_incarnation_route_insert", type: "trigger", owner: "session_routes", sql: """
            CREATE TRIGGER routed_session_incarnation_route_insert
              AFTER INSERT ON session_routes BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id=CAST(NEW.session_id AS BLOB);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(id AS BLOB) FROM sessions WHERE id=NEW.session_id COLLATE BINARY
                    AND typeof(id)='text' AND length(CAST(id AS BLOB)) BETWEEN 1 AND 4096
                    AND instr(CAST(id AS BLOB),x'00')=0;
              END
            """),
        .init(name: "routed_session_incarnation_route_delete", type: "trigger", owner: "session_routes", sql: """
            CREATE TRIGGER routed_session_incarnation_route_delete
              AFTER DELETE ON session_routes BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id=CAST(OLD.session_id AS BLOB);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(id AS BLOB) FROM sessions WHERE id=OLD.session_id COLLATE BINARY
                    AND typeof(id)='text' AND length(CAST(id AS BLOB)) BETWEEN 1 AND 4096
                    AND instr(CAST(id AS BLOB),x'00')=0;
              END
            """),
        .init(name: "routed_session_incarnation_route_update", type: "trigger", owner: "session_routes", sql: """
            CREATE TRIGGER routed_session_incarnation_route_update
              AFTER UPDATE OF session_id,project_path ON session_routes
              WHEN CAST(OLD.session_id AS BLOB) IS NOT CAST(NEW.session_id AS BLOB)
                OR CAST(OLD.project_path AS BLOB) IS NOT CAST(NEW.project_path AS BLOB)
              BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id=CAST(OLD.session_id AS BLOB)
                  OR session_id=CAST(NEW.session_id AS BLOB);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(id AS BLOB) FROM sessions
                    WHERE (id=OLD.session_id COLLATE BINARY OR id=NEW.session_id COLLATE BINARY)
                    AND typeof(id)='text' AND length(CAST(id AS BLOB)) BETWEEN 1 AND 4096
                    AND instr(CAST(id AS BLOB),x'00')=0;
              END
            """),
        .init(name: "routed_session_incarnation_immutable", type: "trigger", owner: "routed_session_incarnation", sql: """
            CREATE TRIGGER routed_session_incarnation_immutable
              BEFORE UPDATE ON routed_session_incarnation
              BEGIN SELECT RAISE(ABORT,'session incarnation is immutable'); END
            """),
        .init(name: "routed_session_incarnation_project_insert", type: "trigger", owner: "projects", sql: """
            CREATE TRIGGER routed_session_incarnation_project_insert
              AFTER INSERT ON projects BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id IN (
                  SELECT CAST(id AS BLOB) FROM sessions WHERE project_id=NEW.id COLLATE BINARY);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(id AS BLOB) FROM sessions WHERE project_id=NEW.id COLLATE BINARY
                    AND typeof(id)='text' AND length(CAST(id AS BLOB)) BETWEEN 1 AND 4096
                    AND instr(CAST(id AS BLOB),x'00')=0;
              END
            """),
        .init(name: "routed_session_incarnation_project_delete", type: "trigger", owner: "projects", sql: """
            CREATE TRIGGER routed_session_incarnation_project_delete
              AFTER DELETE ON projects BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id IN (
                  SELECT CAST(id AS BLOB) FROM sessions WHERE project_id=OLD.id COLLATE BINARY);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(id AS BLOB) FROM sessions WHERE project_id=OLD.id COLLATE BINARY
                    AND typeof(id)='text' AND length(CAST(id AS BLOB)) BETWEEN 1 AND 4096
                    AND instr(CAST(id AS BLOB),x'00')=0;
              END
            """),
        .init(name: "routed_session_incarnation_project_update", type: "trigger", owner: "projects", sql: """
            CREATE TRIGGER routed_session_incarnation_project_update
              AFTER UPDATE OF id,path,stable_id,created_at,archived_at ON projects
              WHEN CAST(OLD.id AS BLOB) IS NOT CAST(NEW.id AS BLOB)
                OR CAST(OLD.path AS BLOB) IS NOT CAST(NEW.path AS BLOB)
                OR CAST(OLD.stable_id AS BLOB) IS NOT CAST(NEW.stable_id AS BLOB)
                OR OLD.created_at IS NOT NEW.created_at OR OLD.archived_at IS NOT NEW.archived_at
              BEGIN
                DELETE FROM routed_session_incarnation WHERE session_id IN (
                  SELECT CAST(id AS BLOB) FROM sessions
                    WHERE project_id=OLD.id COLLATE BINARY OR project_id=NEW.id COLLATE BINARY);
                INSERT INTO routed_session_incarnation(session_id)
                  SELECT CAST(id AS BLOB) FROM sessions
                    WHERE (project_id=OLD.id COLLATE BINARY OR project_id=NEW.id COLLATE BINARY)
                    AND typeof(id)='text' AND length(CAST(id AS BLOB)) BETWEEN 1 AND 4096
                    AND instr(CAST(id AS BLOB),x'00')=0;
              END
            """)
    ]

    /// - Input: the unpublished predecessor connection.
    /// - Output: explicit refusal if an unstamped namespace already exists.
    /// - What: never adopt a preexisting or partial identity table.
    /// - Dependencies: exact reserved sqlite_schema inspection.
    static func requireUninstalled(on db: Connection) throws {
        guard try installed(on: db).isEmpty else { throw Failure.invalidSchema }
    }

    /// - Input: connection in the caller's immediate migration transaction.
    /// - Output: one initial identity per eligible existing row and immutable triggers.
    /// - What: creation/backfill only here, never during a read; transaction and stamp are caller-owned.
    /// - Dependencies: exact DDL, SQLite AUTOINCREMENT, metadata/data verification.
    static func installWithinMigration(on db: Connection) throws {
        try requireUninstalled(on: db)
        for definition in definitions { try db.execute(definition.sql) }
        try db.execute("""
            INSERT INTO routed_session_incarnation(session_id)
              SELECT CAST(id AS BLOB) FROM sessions WHERE typeof(id)='text'
                AND length(CAST(id AS BLOB)) BETWEEN 1 AND 4096 AND instr(CAST(id AS BLOB),x'00')=0
            """)
        try verify(on: db)
    }

    /// - Input: prepared SQLite connection at startup or migration.
    /// - Output: verified exact DDL, one-to-one live identity coverage and sequence.
    /// - What: do not repair missing identities or reuse old counters.
    /// - Dependencies: exact metadata, bounded anti-join existence and sqlite_sequence.
    static func verify(on db: Connection) throws {
        try verifyMetadata(on: db)
        guard try db.scalar("""
            SELECT 1 FROM sessions s WHERE typeof(s.id)='text'
              AND length(CAST(s.id AS BLOB)) BETWEEN 1 AND 4096 AND instr(CAST(s.id AS BLOB),x'00')=0
              AND NOT EXISTS(SELECT 1 FROM routed_session_incarnation i WHERE i.session_id=CAST(s.id AS BLOB))
            LIMIT 1
            """) == nil,
            try db.scalar("""
            SELECT 1 FROM routed_session_incarnation i
              WHERE NOT EXISTS(SELECT 1 FROM sessions s WHERE s.id=CAST(i.session_id AS TEXT) COLLATE BINARY
                AND typeof(s.id)='text' AND CAST(s.id AS BLOB)=i.session_id)
            LIMIT 1
            """) == nil,
            try db.scalar("""
            SELECT CASE WHEN
              (SELECT COUNT(*) FROM sqlite_sequence WHERE name='routed_session_incarnation')<=1
              AND (SELECT COUNT(*) FROM sqlite_sequence WHERE name='routed_session_incarnation'
                     AND (typeof(seq)<>'integer' OR seq<0))=0
              AND COALESCE((SELECT MAX(seq) FROM sqlite_sequence WHERE name='routed_session_incarnation'),0)
                    >= COALESCE((SELECT MAX(incarnation) FROM routed_session_incarnation),0)
            THEN 1 ELSE 0 END
            """) as? Int64 == 1 else { throw Failure.invalidSchema }
    }

    /// - Input: the actual current registry transaction.
    /// - Output: exact read-only verification of all required table and trigger definitions.
    /// - What: no fresh authority if a trigger disappeared or the table was replaced.
    /// - Dependencies: bounded reserved sqlite_schema inspection.
    static func verifyMetadata(on db: Connection) throws {
        let rows = try installed(on: db)
        guard rows.count == definitions.count else { throw Failure.invalidSchema }
        _ = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT id,project_id,directory,created_at,is_archived,parent_session_id,subagent_status
            FROM main.sessions LIMIT 0
            """))
        _ = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT id,path,stable_id,created_at,archived_at FROM main.projects LIMIT 0
            """))
        _ = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT session_id,project_path,updated_at FROM main.session_routes LIMIT 0
            """))
        for definition in definitions {
            guard let row = rows.first(where: { $0.count == 4 && $0[0] as? String == definition.name }),
                  row[1] as? String == definition.type, row[2] as? String == definition.owner,
                  let actual = row[3] as? String, actual.utf8.elementsEqual(definition.sql.utf8)
            else { throw Failure.invalidSchema }
        }
    }

    /// - Input: exclusively owned explicit reset connection.
    /// - Output: removed identity namespace before dropping sessions/projects.
    /// - What: the reset must also revoke the old prepared generation.
    /// - Dependencies: fixed table and trigger names.
    static func dropForExplicitReset(on db: Connection) throws {
        try db.execute("""
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_route_update;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_route_insert;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_route_delete;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_project_update;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_project_insert;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_project_delete;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_update;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_insert;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_delete;
            DROP TRIGGER IF EXISTS main.routed_session_incarnation_immutable;
            DROP TABLE IF EXISTS main.routed_session_incarnation;
            """)
    }

    /// - Input: existing SQL connection.
    /// - Output: fixed namespace metadata including unexpected collisions.
    /// - What: limit results to the expected size plus one.
    /// - Dependencies: SQLiteSafeQuery, main.sqlite_schema.
    private static func installed(on db: Connection) throws -> [[Binding?]] {
        try SQLiteSafeQuery.rows(db.prepare("""
            SELECT name,type,tbl_name,sql FROM main.sqlite_schema
            WHERE name='routed_session_incarnation' OR name GLOB 'routed_session_incarnation_*'
              OR (tbl_name='routed_session_incarnation' AND type IN ('trigger','index') AND sql IS NOT NULL)
            LIMIT 12
            """))
    }
}
