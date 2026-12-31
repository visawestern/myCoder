import Foundation
import SQLite

enum ProjectRemoteTargetStoreError: Error, Equatable {
    case invalidSchema
    case invalidTarget
    case projectUnavailable
    case invalidRecord
    case invalidPage
    case staleRecord
}

/// Explicitly migrated passive registry schema. Its owner-change revision
/// is a monotone stamp within a nonreused schema epoch, not an authorization.
/// DDL is explicit, additive, empty on first install, and removes no legacy
/// project data. It does not import Git remotes, credentials or grant facts.
struct ProjectRemoteTargetRegistryStamp: Equatable, Sendable {
    let epoch: UUID
    let ownerRevision: Int64
}

enum ProjectRemoteTargetSchema {
    private struct Definition: Sendable {
        let name: String
        let type: String
        let owner: String
        let sql: String
    }

    /// Keep an ID tombstone but remove destination/owner data. A terminal
    /// revision can be revoked without integer overflow.
    static let revokeAssignment = """
        revision=CASE WHEN revision<9223372036854775807 THEN revision+1 ELSE revision END,
        state='revoked',project_created_at=NULL,project_stable_id=NULL,
        project_root=NULL,host=NULL,login=NULL,port=NULL,remote_root=NULL,host_key_sha256=NULL
        """

    private static let state = Definition(name: "project_remote_target_state", type: "table",
        owner: "project_remote_target_state", sql: """
        CREATE TABLE project_remote_target_state (
          id INTEGER PRIMARY KEY CHECK(id=1),
          epoch TEXT NOT NULL COLLATE BINARY CHECK(typeof(epoch)='text' AND length(epoch)=36),
          owner_revision INTEGER NOT NULL CHECK(typeof(owner_revision)='integer' AND owner_revision>=0)
        )
        """)

    private static let records = Definition(name: "project_remote_target", type: "table",
        owner: "project_remote_target", sql: """
        CREATE TABLE project_remote_target (
          id TEXT PRIMARY KEY NOT NULL COLLATE BINARY CHECK(typeof(id)='text' AND length(id)=36),
          revision INTEGER NOT NULL CHECK(typeof(revision)='integer' AND revision>=1),
          state TEXT NOT NULL CHECK(state IN ('recorded','revoked')),
          project_created_at INTEGER,
          project_stable_id BLOB,
          project_root BLOB,
          host TEXT COLLATE BINARY,
          login TEXT COLLATE BINARY,
          port INTEGER,
          remote_root BLOB,
          host_key_sha256 BLOB,
          CHECK(
            (state='recorded'
              AND typeof(project_created_at)='integer' AND project_created_at>0
              AND typeof(project_stable_id)='blob' AND length(project_stable_id) BETWEEN 1 AND 1024
              AND typeof(project_root)='blob' AND length(project_root) BETWEEN 2 AND 4096
              AND typeof(host)='text' AND length(host) BETWEEN 1 AND 253
              AND typeof(login)='text' AND length(login) BETWEEN 1 AND 128
              AND typeof(port)='integer' AND port BETWEEN 1 AND 65535
              AND typeof(remote_root)='blob' AND length(remote_root) BETWEEN 2 AND 4096
              AND typeof(host_key_sha256)='blob' AND length(host_key_sha256)=32)
            OR (state='revoked' AND project_created_at IS NULL
              AND project_stable_id IS NULL AND project_root IS NULL AND host IS NULL
              AND login IS NULL AND port IS NULL AND remote_root IS NULL AND host_key_sha256 IS NULL)
          )
        )
        """)

    private static let definitions: [Definition] = [
        state, records,
        .init(name: "project_remote_target_owner", type: "index", owner: "project_remote_target", sql: """
            CREATE INDEX project_remote_target_owner
              ON project_remote_target(project_stable_id,project_root,project_created_at,id) WHERE state='recorded'
            """),
        .init(name: "project_remote_target_project_delete", type: "trigger", owner: "projects", sql: """
            CREATE TRIGGER project_remote_target_project_delete
              AFTER DELETE ON projects BEGIN
                UPDATE project_remote_target_state SET owner_revision=owner_revision+1 WHERE id=1;
                UPDATE project_remote_target SET \(revokeAssignment)
                  WHERE state='recorded' AND (project_stable_id=CAST(OLD.stable_id AS BLOB)
                    OR project_root=CAST(OLD.path AS BLOB) OR project_root=CAST(OLD.id AS BLOB));
              END
            """),
        .init(name: "project_remote_target_no_reuse", type: "trigger", owner: "project_remote_target", sql: """
            CREATE TRIGGER project_remote_target_no_reuse
              BEFORE INSERT ON project_remote_target
              WHEN EXISTS(SELECT 1 FROM project_remote_target WHERE id=NEW.id COLLATE BINARY)
              BEGIN SELECT RAISE(ABORT,'project remote target ID already exists'); END
            """),
        .init(name: "project_remote_target_no_delete", type: "trigger", owner: "project_remote_target", sql: """
            CREATE TRIGGER project_remote_target_no_delete
              BEFORE DELETE ON project_remote_target
              BEGIN SELECT RAISE(ABORT,'project remote target IDs are retained'); END
            """),
        .init(name: "project_remote_target_revision", type: "trigger", owner: "project_remote_target", sql: """
            CREATE TRIGGER project_remote_target_revision
              BEFORE UPDATE ON project_remote_target
              WHEN CAST(OLD.id AS BLOB) IS NOT CAST(NEW.id AS BLOB) OR OLD.state='revoked'
                OR (NEW.state='recorded' AND (OLD.revision=9223372036854775807 OR
                  NEW.revision<>OLD.revision+1
                  OR NEW.project_created_at IS NOT OLD.project_created_at
                  OR NEW.project_stable_id IS NOT OLD.project_stable_id OR NEW.project_root IS NOT OLD.project_root))
                OR (NEW.state='revoked' AND NEW.revision<>
                  CASE WHEN OLD.revision<9223372036854775807 THEN OLD.revision+1 ELSE OLD.revision END)
              BEGIN SELECT RAISE(ABORT,'invalid project remote target revision'); END
            """),
        // Persistent ownership is the stable project ID, exact root and
        // creation stamp, not implicit SQLite rowid (which VACUUM can change).
        // Inserting a replacement row or duplicate stable ID invalidates any
        // retained record even with foreign_keys/recursive_triggers disabled.
        .init(name: "project_remote_target_project_insert", type: "trigger", owner: "projects", sql: """
            CREATE TRIGGER project_remote_target_project_insert
              AFTER INSERT ON projects BEGIN
                UPDATE project_remote_target_state SET owner_revision=owner_revision+1 WHERE id=1;
                UPDATE project_remote_target SET \(revokeAssignment)
                  WHERE state='recorded' AND (project_stable_id=CAST(NEW.stable_id AS BLOB)
                    OR project_root=CAST(NEW.path AS BLOB) OR project_root=CAST(NEW.id AS BLOB));
              END
            """),
        .init(name: "project_remote_target_project_update", type: "trigger", owner: "projects", sql: """
            CREATE TRIGGER project_remote_target_project_update
              AFTER UPDATE ON projects
              WHEN OLD.rowid IS NOT NEW.rowid OR OLD.created_at IS NOT NEW.created_at
                OR CAST(OLD.id AS BLOB) IS NOT CAST(NEW.id AS BLOB)
                OR CAST(OLD.path AS BLOB) IS NOT CAST(NEW.path AS BLOB)
                OR CAST(OLD.stable_id AS BLOB) IS NOT CAST(NEW.stable_id AS BLOB)
                OR OLD.archived_at IS NOT NEW.archived_at
              BEGIN
                UPDATE project_remote_target_state SET owner_revision=owner_revision+1 WHERE id=1;
                UPDATE project_remote_target SET \(revokeAssignment)
                  WHERE state='recorded' AND (project_stable_id=CAST(OLD.stable_id AS BLOB)
                    OR project_stable_id=CAST(NEW.stable_id AS BLOB) OR project_root=CAST(OLD.path AS BLOB)
                    OR project_root=CAST(OLD.id AS BLOB) OR project_root=CAST(NEW.path AS BLOB)
                    OR project_root=CAST(NEW.id AS BLOB));
              END
            """)
    ]

    /// - Input: the prospective predecessor connection, before migration DDL.
    /// - Output: no existing target-registry objects or explicit refusal.
    /// - What: never adopt an unstamped/partially installed namespace as owner data.
    /// - Dependencies: exact namespace inspection.
    static func requireUninstalled(on db: Connection) throws {
        guard try installed(on: db).isEmpty else { throw ProjectRemoteTargetStoreError.invalidSchema }
    }

    /// - Input: an exclusively prepared, caller-owned schema connection.
    /// - Output: verified passive schema or an explicit failure.
    /// - What: install once into an empty namespace; never heal partial or altered objects.
    /// - Dependencies: balanced SQLite savepoint and exact schema verification.
    static func ensure(on db: Connection) throws {
        try withRegistrySavepoint(on: db) {
            let rows = try installed(on: db)
            guard rows.isEmpty || rows.count == definitions.count else {
                throw ProjectRemoteTargetStoreError.invalidSchema
            }
            if rows.isEmpty {
                for definition in definitions { try db.execute(definition.sql) }
                try db.run("INSERT INTO main.project_remote_target_state(id,epoch,owner_revision) VALUES(1,?,0)", UUID().uuidString)
            }
            try verify(on: db)
        }
    }

    /// Preserve both failures when SQLite cannot unwind a savepoint. A failed
    /// rollback must never be followed by a release that could commit changes.
    private struct SavepointCleanupFailure: Error {
        let operation: any Error
        let cleanup: any Error
    }

    /// - Input: the exclusively prepared schema connection and one install block.
    /// - Output: release on success, or rollback and release before rethrowing the operation error.
    /// - What: the vendored savepoint helper only rolls back TO on failure; this also
    ///   removes the savepoint without aborting any caller-owned outer transaction.
    /// - Dependencies: an exclusive caller, unique SQL-safe local name and SQLite savepoints.
    private static func withRegistrySavepoint(on db: Connection, _ operation: () throws -> Void) throws {
        let name = "project_remote_target_registry_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        try db.execute("SAVEPOINT \(name)")
        do {
            try operation()
            try db.execute("RELEASE SAVEPOINT \(name)")
        } catch {
            let original = error
            do {
                try db.execute("ROLLBACK TO SAVEPOINT \(name)")
                try db.execute("RELEASE SAVEPOINT \(name)")
            } catch {
                throw SavepointCleanupFailure(operation: original, cleanup: error)
            }
            throw original
        }
    }

    /// - Input: a real SQLite connection.
    /// - Output: the existing registry incarnation, or explicit failure.
    /// - What: read-only exact DDL and one epoch row; never repair or insert.
    /// - Dependencies: sqlite_schema, stable epoch and SQLiteSafeQuery.
    @discardableResult
    static func verify(on db: Connection) throws -> UUID {
        try verifiedStamp(on: db).epoch
    }

    /// - Input: actual SQLite connection.
    /// - Output: exact schema epoch and monotone project-identity revision.
    /// - What: verify metadata and disallow ABA of an owner removed/recreated within this schema.
    /// - Dependencies: read-only exact DDL inspection and one state row.
    static func verifiedStamp(on db: Connection) throws -> ProjectRemoteTargetRegistryStamp {
        let rows = try installed(on: db)
        guard rows.count == definitions.count else { throw ProjectRemoteTargetStoreError.invalidSchema }
        for definition in definitions {
            guard let row = rows.first(where: { $0.count == 4 && $0[0] as? String == definition.name }),
                  row[1] as? String == definition.type, row[2] as? String == definition.owner,
                  let actual = row[3] as? String, actual.utf8.elementsEqual(definition.sql.utf8)
            else { throw ProjectRemoteTargetStoreError.invalidSchema }
        }
        _ = try SQLiteSafeQuery.rows(db.prepare("SELECT rowid,id,path,stable_id,created_at,archived_at FROM main.projects LIMIT 0"))
        let values = try SQLiteSafeQuery.rows(db.prepare("SELECT id,epoch,owner_revision FROM main.project_remote_target_state LIMIT 2"))
        guard values.count == 1, let row = values.first, row.count == 3, row[0] as? Int64 == 1,
              let spelling = row[1] as? String, let epoch = UUID(uuidString: spelling),
              epoch.uuidString.utf8.elementsEqual(spelling.utf8),
              let revision = row[2] as? Int64, revision >= 0 else { throw ProjectRemoteTargetStoreError.invalidSchema }
        return .init(epoch: epoch, ownerRevision: revision)
    }

    /// - Input: none; literal schema definitions and one registry state row.
    /// - Output: one scalar statement for the existing no-follow raw SQLite backup verifier.
    /// - What: verify the complete reserved namespace and canonical epoch without opening or altering it.
    /// - Dependencies: exact DDL and SQL literal quoting.
    static func verifiedBackupSchemaSQL() -> String {
        let match = definitions.map { definition in
            "(name=\(sqlLiteral(definition.name)) AND type=\(sqlLiteral(definition.type)) "
            + "AND tbl_name=\(sqlLiteral(definition.owner)) AND CAST(sql AS BLOB)=CAST(\(sqlLiteral(definition.sql)) AS BLOB))"
        }.joined(separator: " OR ")
        return """
            SELECT CASE WHEN
              (SELECT COUNT(*) FROM main.sqlite_schema WHERE name='project_remote_target'
                OR name GLOB 'project_remote_target_*' OR (tbl_name IN ('project_remote_target','project_remote_target_state')
                    AND type IN ('trigger','index') AND sql IS NOT NULL))=\(definitions.count)
              AND (SELECT COUNT(*) FROM main.sqlite_schema WHERE \(match))=\(definitions.count)
              AND (SELECT COUNT(*) FROM main.project_remote_target_state)=1
              AND (SELECT COUNT(*) FROM main.project_remote_target_state WHERE id=1 AND typeof(epoch)='text'
                AND length(epoch)=36 AND substr(epoch,9,1)='-' AND substr(epoch,14,1)='-'
                AND substr(epoch,19,1)='-' AND substr(epoch,24,1)='-'
                AND length(replace(epoch,'-',''))=32 AND replace(epoch,'-','') NOT GLOB '*[^0-9A-F]*'
                AND typeof(owner_revision)='integer' AND owner_revision>=0)=1
            THEN 1 ELSE 0 END
            """
    }

    /// - Input: fixed schema definition text, never arbitrary model or file data.
    /// - Output: SQLite literal including exact quote escaping.
    /// - What: preserve original authoritative SQL definition bytes in backup comparison.
    /// - Dependencies: SQL single-quote literal syntax.
    private static func sqlLiteral(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    /// - Input: explicitly reset synthetic or future authorized full-reset database.
    /// - Output: removed registry schema, including no reusable incarnation.
    /// - What: remove only this namespace, in dependency order.
    /// - Dependencies: fixed SQLite trigger and table names.
    static func dropForExplicitReset(on db: Connection) throws {
        try db.execute("""
            DROP TRIGGER IF EXISTS main.project_remote_target_project_update;
            DROP TRIGGER IF EXISTS main.project_remote_target_project_insert;
            DROP TRIGGER IF EXISTS main.project_remote_target_project_delete;
            DROP TRIGGER IF EXISTS main.project_remote_target_revision;
            DROP TRIGGER IF EXISTS main.project_remote_target_no_delete;
            DROP TRIGGER IF EXISTS main.project_remote_target_no_reuse;
            DROP TABLE IF EXISTS main.project_remote_target;
            DROP TABLE IF EXISTS main.project_remote_target_state;
            """)
    }

    /// - Input: SQLite connection.
    /// - Output: exact reserved schema objects, including unexpected prefix collisions.
    /// - What: bounded schema inspection, never read project data.
    /// - Dependencies: SQLiteSafeQuery.
    private static func installed(on db: Connection) throws -> [[Binding?]] {
        try SQLiteSafeQuery.rows(db.prepare("""
            SELECT name,type,tbl_name,sql FROM main.sqlite_schema
            WHERE name='project_remote_target' OR name GLOB 'project_remote_target_*'
              OR (tbl_name IN ('project_remote_target','project_remote_target_state')
                  AND type IN ('trigger','index') AND sql IS NOT NULL)
            LIMIT 10
            """))
    }
}
