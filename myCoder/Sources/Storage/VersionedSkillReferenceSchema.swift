import Foundation
import SQLite

/// Additive v12 storage for separately reviewed, app-authored inert notes.
/// It is independent of the v11 edition, license and verification facts.
/// Installing this schema creates no note, selection, tool or model action.
enum VersionedSkillReferenceSchema {
    static let maximumNoteBytes = 2_048
    enum Failure: Error, Equatable {
        case incompleteExistingReferences
        case invalidStructure(String)
    }

    private typealias Limits = VersionedSkillCatalogLimits
    private static let columns: [(String, [String])] = [
        ("versioned_skill_reference_note", [
            "note_id", "edition_id", "body_sha256", "editorial_id", "editorial_source",
            "reviewer_declared", "reviewed_at", "note_sha256", "note_utf8"
        ]),
        ("versioned_skill_reference_head", ["edition_id", "note_id"])
    ]
    private static let triggerOwners: [(String, String)] = [
        ("versioned_skill_reference_note_owner", "versioned_skill_reference_note"),
        ("versioned_skill_reference_note_immutable_update", "versioned_skill_reference_note"),
        ("versioned_skill_reference_note_immutable_delete", "versioned_skill_reference_note"),
        ("versioned_skill_reference_note_revision", "versioned_skill_reference_note"),
        ("versioned_skill_reference_head_owner_insert", "versioned_skill_reference_head"),
        ("versioned_skill_reference_head_owner_update", "versioned_skill_reference_head"),
        ("versioned_skill_reference_head_ai", "versioned_skill_reference_head"),
        ("versioned_skill_reference_head_au", "versioned_skill_reference_head"),
        ("versioned_skill_reference_head_ad", "versioned_skill_reference_head")
    ]

    /// - Input: the existing migration's prepared connection.
    /// - Output: complete empty note schema or verified existing structure.
    /// - What: adds only new objects atomically; never populates or guesses a note.
    /// - Dependencies: existing v11 catalog revision and SQLite transaction.
    static func ensure(on db: Connection) throws {
        try VersionedSkillCatalogSchema.verify(on: db)
        let count = try installedTableCount(db)
        if count == columns.count {
            try verify(on: db)
            return
        }
        guard count == 0 else { throw Failure.incompleteExistingReferences }
        try db.transaction(.immediate) {
            let current = try installedTableCount(db)
            if current == columns.count {
                try verify(on: db)
                return
            }
            guard current == 0 else { throw Failure.incompleteExistingReferences }
            try createTables(on: db)
            try createOwnershipTriggers(on: db)
            try createRevisionTriggers(on: db)
            try verify(on: db)
        }
    }

    /// - Input: one ready SQLite connection.
    /// - Output: bounded read-only shape verification or error.
    /// - What: verifies expected schema and revision without loading guide
    ///   bodies or notes and without interpreting editorial data.
    /// - Dependencies: SQLite schema metadata.
    static func verify(on db: Connection) throws {
        for (table, expected) in columns {
            let type = try db.scalar("SELECT type FROM pragma_table_list(?) WHERE schema = 'main' AND name = ?",
                                     table, table) as? String
            let actual = try SQLiteSafeQuery.rows(db.prepare("PRAGMA main.table_info(\(table))"))
                .compactMap { $0[1] as? String }
            guard type == "table", actual == expected else { throw Failure.invalidStructure(table) }
        }
        for (name, table) in triggerOwners {
            let owner = try db.scalar("SELECT tbl_name FROM main.sqlite_schema WHERE type='trigger' AND name=?", name)
                as? String
            guard owner == table else { throw Failure.invalidStructure(name) }
        }
        let index = "versioned_skill_reference_note_history"
        let indexOwner = try db.scalar("SELECT tbl_name FROM main.sqlite_schema WHERE type='index' AND name=?", index)
            as? String
        guard indexOwner == "versioned_skill_reference_note" else { throw Failure.invalidStructure(index) }
        guard let revision = try db.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64,
              revision >= 0 else { throw Failure.invalidStructure("versioned_skill_catalog_revision") }
    }

    /// - Input: fixed reference-table structure, trigger and index metadata.
    /// - Output: one read-only scalar for the no-follow backup verifier.
    /// - What: reuses startup's exact column and ownership expectations without reading note bodies.
    /// - Dependencies: authoritative reference metadata and SQLite scalar queries.
    static func verifiedBackupStructureSQL() -> String {
        let tables = columns.map { table, expected in
            RoutedV17LibraryBackupSQL.table(table, columns: expected)
        }
        let indexes = [("versioned_skill_reference_note_history", "versioned_skill_reference_note")]
        return RoutedV17LibraryBackupSQL.scalar(tables
            + RoutedV17LibraryBackupSQL.objects(triggerOwners, type: "trigger")
            + RoutedV17LibraryBackupSQL.objects(indexes, type: "index")
            + [RoutedV17LibraryBackupSQL.catalogRevision])
    }

    /// - Input: the existing explicit test reset connection.
    /// - Output: new tables removed in dependency order.
    /// - What: never called by cache-only clearing or a note selection.
    /// - Dependencies: the existing explicit reset path.
    static func dropForExplicitReset(on db: Connection) throws {
        try db.execute("DROP TABLE IF EXISTS main.versioned_skill_reference_head")
        try db.execute("DROP TABLE IF EXISTS main.versioned_skill_reference_note")
    }

    /// - Input: a SQLite connection.
    /// - Output: number of exact expected note table names.
    /// - What: rejects incomplete schema rather than silently treating unknown notes as absent.
    /// - Dependencies: fixed catalog object names and sqlite_schema.
    private static func installedTableCount(_ db: Connection) throws -> Int {
        var count = 0
        for (table, _) in columns {
            if try db.scalar("SELECT 1 FROM main.sqlite_schema WHERE name=? LIMIT 1", table) != nil { count += 1 }
        }
        return count
    }

    /// - Input: the note schema's private transaction connection.
    /// - Output: immutable editorial receipts and explicit per-edition pointers.
    /// - What: note identity and selected edition/body remain separate;
    ///   no verification/compatibility fact is inferred.
    /// - Dependencies: v11 edition/body tables and fixed SQL definitions.
    private static func createTables(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE versioned_skill_reference_note (
                note_id INTEGER PRIMARY KEY CHECK(note_id>0),
                edition_id INTEGER NOT NULL CHECK(typeof(edition_id)='integer' AND edition_id>0),
                \(digestField("body_sha256")),
                editorial_id TEXT NOT NULL COLLATE BINARY CHECK(typeof(editorial_id)='text'
                    AND length(CAST(editorial_id AS BLOB))=36
                    AND editorial_id NOT GLOB '*[^0-9A-F-]*'
                    AND substr(editorial_id,9,1)='-' AND substr(editorial_id,14,1)='-'
                    AND substr(editorial_id,19,1)='-' AND substr(editorial_id,24,1)='-'
                    AND length(replace(editorial_id,'-',''))=32),
                \(textField("editorial_source", limit: Limits.sourceBytes)),
                \(textField("reviewer_declared", limit: Limits.identityBytes)),
                reviewed_at REAL NOT NULL CHECK(typeof(reviewed_at) IN ('integer','real')
                    AND reviewed_at BETWEEN -62135596800.0 AND 253402300799.0),
                \(digestField("note_sha256")),
                note_utf8 BLOB NOT NULL CHECK(typeof(note_utf8)='blob'
                    AND length(note_utf8) BETWEEN 1 AND \(maximumNoteBytes)
                    AND instr(note_utf8, X'00')=0),
                UNIQUE(editorial_id),
                UNIQUE(edition_id,body_sha256,note_sha256),
                UNIQUE(edition_id,note_id),
                FOREIGN KEY(edition_id) REFERENCES versioned_skill_edition(edition_id),
                FOREIGN KEY(body_sha256) REFERENCES versioned_skill_body(body_sha256)
            )
            """)
        try db.execute("""
            CREATE INDEX versioned_skill_reference_note_history
            ON versioned_skill_reference_note(edition_id, note_id DESC)
            """)
        try db.execute("""
            CREATE TABLE versioned_skill_reference_head (
                edition_id INTEGER PRIMARY KEY CHECK(edition_id>0),
                note_id INTEGER NOT NULL UNIQUE CHECK(typeof(note_id)='integer' AND note_id>0),
                FOREIGN KEY(edition_id,note_id) REFERENCES versioned_skill_reference_note(edition_id,note_id)
            )
            """)
    }

    /// - Input: the note schema's private transaction connection.
    /// - Output: exact edition/digest link and immutable approved-note history.
    /// - What: enforces ownership independently of SQLite foreign-key mode,
    ///   rejects implicit REPLACE and does not select imported content.
    /// - Dependencies: existing edition/body metadata.
    private static func createOwnershipTriggers(on db: Connection) throws {
        try db.execute("""
            CREATE TRIGGER versioned_skill_reference_note_owner BEFORE INSERT ON versioned_skill_reference_note
            WHEN NOT EXISTS(SELECT 1 FROM versioned_skill_edition e JOIN versioned_skill_body b
                ON e.body_sha256 COLLATE BINARY=b.body_sha256 COLLATE BINARY
                WHERE e.edition_id=NEW.edition_id AND e.body_sha256=NEW.body_sha256 COLLATE BINARY)
                OR EXISTS(SELECT 1 FROM versioned_skill_reference_note
                    WHERE note_id=NEW.note_id OR editorial_id=NEW.editorial_id COLLATE BINARY
                      OR (edition_id=NEW.edition_id AND body_sha256=NEW.body_sha256 COLLATE BINARY
                          AND note_sha256=NEW.note_sha256 COLLATE BINARY))
            BEGIN SELECT RAISE(ABORT,'unknown note owner or existing immutable receipt'); END
            """)
        for operation in ["UPDATE", "DELETE"] {
            try db.execute("""
                CREATE TRIGGER versioned_skill_reference_note_immutable_\(operation.lowercased())
                BEFORE \(operation) ON versioned_skill_reference_note
                BEGIN SELECT RAISE(ABORT,'immutable editorial note history'); END
                """)
        }
        for operation in ["INSERT", "UPDATE"] {
            let existingOrRebound = operation == "UPDATE"
                ? "NEW.edition_id IS NOT OLD.edition_id OR "
                : "EXISTS(SELECT 1 FROM versioned_skill_reference_head WHERE edition_id=NEW.edition_id OR note_id=NEW.note_id) OR "
            try db.execute("""
                CREATE TRIGGER versioned_skill_reference_head_owner_\(operation.lowercased())
                BEFORE \(operation) ON versioned_skill_reference_head
                WHEN \(existingOrRebound)NOT EXISTS(SELECT 1 FROM versioned_skill_reference_note
                    WHERE edition_id=NEW.edition_id AND note_id=NEW.note_id)
                BEGIN SELECT RAISE(ABORT,'reference head note owner mismatch'); END
                """)
        }
    }

    /// - Input: the note schema's private transaction connection.
    /// - Output: revision changes only on actual note or pointer changes.
    /// - What: invalidates old metadata receipts, without updating the search FTS
    ///   content or modifying any guide edition.
    /// - Dependencies: the existing v11 revision row.
    private static func createRevisionTriggers(on db: Connection) throws {
        let bump = """
            UPDATE versioned_skill_catalog_revision SET revision=revision+1 WHERE id=1;
            SELECT CASE WHEN changes()!=1 THEN RAISE(ABORT,'catalog revision missing') END;
            """
        try db.execute("""
            CREATE TRIGGER versioned_skill_reference_note_revision AFTER INSERT ON versioned_skill_reference_note
            BEGIN \(bump) END
            """)
        try db.execute("""
            CREATE TRIGGER versioned_skill_reference_head_ai AFTER INSERT ON versioned_skill_reference_head
            BEGIN \(bump) END
            """)
        try db.execute("""
            CREATE TRIGGER versioned_skill_reference_head_au AFTER UPDATE ON versioned_skill_reference_head
            WHEN NEW.note_id IS NOT OLD.note_id
            BEGIN \(bump) END
            """)
        try db.execute("""
            CREATE TRIGGER versioned_skill_reference_head_ad AFTER DELETE ON versioned_skill_reference_head
            BEGIN \(bump) END
            """)
    }

    /// - Input: one fixed schema name and byte ceiling.
    /// - Output: literal bounded text declaration.
    /// - What: exact byte storage; typed editorial store checks declared identity.
    /// - Dependencies: SQLite BINARY collation.
    private static func textField(_ name: String, limit: Int) -> String {
        "\(name) TEXT NOT NULL COLLATE BINARY CHECK(typeof(\(name))='text'" +
            " AND length(CAST(\(name) AS BLOB)) BETWEEN 1 AND \(limit) AND instr(\(name),char(0))=0)"
    }

    /// - Input: one fixed digest field name.
    /// - Output: literal lowerhex SHA-256 constraint.
    /// - What: verifies shape, not actual editorial approval or hash.
    /// - Dependencies: SQLite GLOB and text field declaration.
    private static func digestField(_ name: String) -> String {
        textField(name, limit: 64) + " CHECK(length(\(name))=64 AND \(name) NOT GLOB '*[^0-9a-f]*')"
    }
}
