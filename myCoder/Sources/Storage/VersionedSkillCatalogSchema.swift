import Foundation
import SQLite

/// Application-wide, inert documentation catalog in the existing shared DB.
/// No active skill registration, tool invocation or transport is attached.
enum VersionedSkillCatalogSchema {
    enum Failure: Error, Equatable {
        case incompleteExistingCatalog
        case invalidStructure(String)
    }

    private typealias Limits = VersionedSkillCatalogLimits

    private static let columns: [(String, [String])] = [
        ("versioned_skill_guide", ["guide_id", "created_at"]),
        ("versioned_skill_body", ["body_sha256", "markdown_utf8", "byte_count"]),
        ("versioned_skill_edition", [
            "edition_id", "guide_id", "version_label", "source_origin", "source_locator", "source_revision",
            "license_id", "license_notice", "author_declared", "name", "summary", "category", "tags", "stack",
            "declared_requirements", "body_sha256", "imported_at"
        ]),
        ("versioned_skill_head", ["guide_id", "edition_id"]),
        ("versioned_skill_verification", [
            "verification_id", "edition_id", "body_sha256", "check_kind", "environment", "outcome",
            "observed_at", "detail"
        ]),
        ("versioned_skill_catalog_revision", ["id", "revision"]),
        ("versioned_skill_search", ["name", "summary", "tags", "stack"])
    ]

    private static let immutableTables = ["versioned_skill_guide", "versioned_skill_body",
                                          "versioned_skill_edition", "versioned_skill_verification"]

    /// - Input: the same prepared connection used by migration.
    /// - Output: a complete empty catalog or an existing verified schema.
    /// - What: creates all schema objects atomically; never silently rebuilds
    ///   an incomplete catalog or rewrites any archived edition.
    /// - Dependencies: SQLite transaction and bounded structure verification.
    static func ensure(on db: Connection) throws {
        let installed = try installedTableCount(db)
        if installed == columns.count {
            try verify(on: db)
            return
        }
        guard installed == 0 else { throw Failure.incompleteExistingCatalog }
        try db.transaction(.immediate) {
            // Another opener may have completed initialization while we waited.
            let current = try installedTableCount(db)
            if current == columns.count {
                try verify(on: db)
                return
            }
            guard current == 0 else { throw Failure.incompleteExistingCatalog }
            try createTables(on: db)
            try createTriggers(on: db)
            try verify(on: db)
        }
    }

    /// - Input: one configured catalog connection.
    /// - Output: bounded, read-only schema and FTS receipt or an error.
    /// - What: checks names, columns, trigger ownership, revision and one
    ///   synthetic FTS MATCH; never enumerates guides or loads guide bodies.
    /// - Dependencies: SQLite schema metadata and the catalog's FTS index.
    static func verify(on db: Connection) throws {
        for (table, expected) in columns {
            let kind = try db.scalar("SELECT type FROM pragma_table_list(?) WHERE schema = 'main' AND name = ?",
                                     table, table) as? String
            let actual = try SQLiteSafeQuery.rows(db.prepare("PRAGMA main.table_info(\(table))"))
                .compactMap { $0[1] as? String }
            guard kind == (table == "versioned_skill_search" ? "virtual" : "table"), actual == expected else {
                throw Failure.invalidStructure(table)
            }
        }
        for (name, table) in triggerOwners {
            let owner = try db.scalar("SELECT tbl_name FROM main.sqlite_schema WHERE type = 'trigger' AND name = ?", name)
                as? String
            guard owner == table else { throw Failure.invalidStructure(name) }
        }
        for (name, table) in [("versioned_skill_edition_history", "versioned_skill_edition"),
                              ("versioned_skill_verification_edition", "versioned_skill_verification")] {
            let owner = try db.scalar("SELECT tbl_name FROM main.sqlite_schema WHERE type = 'index' AND name = ?", name)
                as? String
            guard owner == table else { throw Failure.invalidStructure(name) }
        }
        let revision = try db.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id = 1") as? Int64
        guard let revision, revision >= 0 else { throw Failure.invalidStructure("versioned_skill_catalog_revision") }
        let token = "mycoderguidestartup" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        _ = try db.scalar("SELECT rowid FROM versioned_skill_search WHERE versioned_skill_search MATCH ? LIMIT 1", token)
    }

    /// - Input: fixed catalog structure and metadata-only FTS token.
    /// - Output: one read-only scalar used by the no-follow backup verifier.
    /// - What: checks the same ordered columns, owners, revision and search capability as startup.
    /// - Dependencies: authoritative catalog metadata and SQLite scalar queries.
    static func verifiedBackupStructureSQL() -> String {
        let tables = columns.map { table, expected in
            RoutedV17LibraryBackupSQL.table(table, columns: expected,
                kind: table == "versioned_skill_search" ? "virtual" : "table")
        }
        let indexes = [("versioned_skill_edition_history", "versioned_skill_edition"),
                       ("versioned_skill_verification_edition", "versioned_skill_verification")]
        let token = "mycoderv18backup" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        return RoutedV17LibraryBackupSQL.scalar(tables
            + RoutedV17LibraryBackupSQL.objects(triggerOwners, type: "trigger")
            + RoutedV17LibraryBackupSQL.objects(indexes, type: "index")
            + [RoutedV17LibraryBackupSQL.catalogRevision,
               "(SELECT COUNT(*) FROM (SELECT rowid FROM versioned_skill_search WHERE versioned_skill_search MATCH '\(token)' LIMIT 1)) IN (0,1)"])
    }

    /// - Input: the existing explicit test database reset connection.
    /// - Output: the catalog objects removed in dependency order.
    /// - What: never used by cache-only clearing or an ordinary import.
    /// - Dependencies: existing test reset path.
    static func dropForExplicitReset(on db: Connection) throws {
        for table in ["versioned_skill_head", "versioned_skill_search", "versioned_skill_verification",
                      "versioned_skill_edition", "versioned_skill_body", "versioned_skill_guide",
                      "versioned_skill_catalog_revision"] {
            try db.execute("DROP TABLE IF EXISTS main.\(table)")
        }
    }

    /// - Input: a SQLite connection.
    /// - Output: number of exact, expected catalog table names.
    /// - What: detects partial creation instead of interpreting missing data as empty.
    /// - Dependencies: sqlite_schema and fixed catalog table names.
    private static func installedTableCount(_ db: Connection) throws -> Int {
        var count = 0
        for (name, _) in columns {
            if try db.scalar("SELECT 1 FROM main.sqlite_schema WHERE name = ? LIMIT 1", name) != nil { count += 1 }
        }
        return count
    }

    /// - Input: catalog initialization's private transaction connection.
    /// - Output: immutable editions/body metadata, explicit heads and FTS index.
    /// - What: all state resides in one database; FTS contains only metadata.
    /// - Dependencies: fixed column declarations and SQLite.
    private static func createTables(on db: Connection) throws {
        try createGuideAndBodyTables(on: db)
        try createEditionTable(on: db)
        try createHeadAndVerificationTables(on: db)
        try createRevisionAndSearchTables(on: db)
    }

    /// - Input: the catalog transaction connection.
    /// - Output: stable guide identities and content-addressed bytes.
    /// - What: body data is kept separate from every search projection.
    /// - Dependencies: fixed field declarations.
    private static func createGuideAndBodyTables(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE versioned_skill_guide (
                \(field("guide_id", limit: Limits.identityBytes)),
                \(timestamp("created_at")),
                PRIMARY KEY(guide_id)
            )
            """)
        try db.execute("""
            CREATE TABLE versioned_skill_body (
                \(digestField("body_sha256")),
                markdown_utf8 BLOB NOT NULL CHECK(typeof(markdown_utf8) = 'blob'),
                byte_count INTEGER NOT NULL CHECK(typeof(byte_count) = 'integer'
                    AND byte_count BETWEEN 1 AND \(Limits.bodyBytes) AND byte_count = length(markdown_utf8)),
                PRIMARY KEY(body_sha256)
            )
            """)
    }

    /// - Input: the catalog transaction connection.
    /// - Output: immutable named editions and their history index.
    /// - What: distinct source revisions cannot overwrite an existing version.
    /// - Dependencies: guide and body tables.
    private static func createEditionTable(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE versioned_skill_edition (
                edition_id INTEGER PRIMARY KEY CHECK(edition_id > 0),
                \(field("guide_id", limit: Limits.identityBytes)),
                \(field("version_label", limit: Limits.identityBytes)),
                \(field("source_origin", limit: Limits.sourceBytes)),
                \(field("source_locator", limit: Limits.sourceBytes)),
                \(field("source_revision", limit: Limits.identityBytes)),
                \(field("license_id", limit: Limits.identityBytes, optional: true)),
                \(field("license_notice", limit: Limits.licenseNoticeBytes, optional: true)),
                \(field("author_declared", limit: Limits.identityBytes, optional: true)),
                \(field("name", limit: Limits.nameBytes)),
                \(field("summary", limit: Limits.summaryBytes)),
                \(field("category", limit: Limits.identityBytes)),
                \(arrayField("tags", limit: Limits.tagStackBytes)),
                \(arrayField("stack", limit: Limits.tagStackBytes, optional: true)),
                \(arrayField("declared_requirements", limit: Limits.requirementsBytes, optional: true)),
                \(digestField("body_sha256", optional: true)),
                \(timestamp("imported_at")),
                CHECK(body_sha256 IS NULL OR (
                    license_id IS NOT NULL AND upper(license_id) NOT IN ('UNKNOWN', 'NOASSERTION', 'NONE')
                    AND license_notice IS NOT NULL)),
                UNIQUE(guide_id, version_label),
                UNIQUE(source_origin, source_locator, source_revision),
                UNIQUE(guide_id, edition_id),
                FOREIGN KEY(guide_id) REFERENCES versioned_skill_guide(guide_id),
                FOREIGN KEY(body_sha256) REFERENCES versioned_skill_body(body_sha256)
            )
            """)
        try db.execute("""
            CREATE INDEX versioned_skill_edition_history ON versioned_skill_edition(guide_id, edition_id DESC)
            """)
    }

    /// - Input: the catalog transaction connection.
    /// - Output: explicit current head and independent observation receipts.
    /// - What: current version selection is not semantic-version inference.
    /// - Dependencies: edition and body tables.
    private static func createHeadAndVerificationTables(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE versioned_skill_head (
                \(field("guide_id", limit: Limits.identityBytes)),
                edition_id INTEGER NOT NULL UNIQUE CHECK(typeof(edition_id) = 'integer' AND edition_id > 0),
                PRIMARY KEY(guide_id),
                FOREIGN KEY(guide_id, edition_id) REFERENCES versioned_skill_edition(guide_id, edition_id)
            )
            """)
        try db.execute("""
            CREATE TABLE versioned_skill_verification (
                verification_id INTEGER PRIMARY KEY CHECK(verification_id > 0),
                edition_id INTEGER NOT NULL CHECK(typeof(edition_id) = 'integer' AND edition_id > 0),
                \(digestField("body_sha256")),
                \(field("check_kind", limit: Limits.identityBytes)),
                \(field("environment", limit: Limits.sourceBytes)),
                outcome TEXT NOT NULL COLLATE BINARY CHECK(outcome IN ('passed', 'failed', 'inconclusive')),
                \(timestamp("observed_at")),
                \(field("detail", limit: Limits.summaryBytes, allowEmpty: true)),
                FOREIGN KEY(edition_id) REFERENCES versioned_skill_edition(edition_id),
                FOREIGN KEY(body_sha256) REFERENCES versioned_skill_body(body_sha256)
            )
            """)
        try db.execute("""
            CREATE INDEX versioned_skill_verification_edition
            ON versioned_skill_verification(edition_id, verification_id DESC)
            """)
    }

    /// - Input: the catalog transaction connection.
    /// - Output: one catalog revision counter and metadata-only FTS index.
    /// - What: no guide text or executable payload is placed in the index.
    /// - Dependencies: FTS5 and catalog metadata.
    private static func createRevisionAndSearchTables(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE versioned_skill_catalog_revision (
                id INTEGER PRIMARY KEY CHECK(id = 1),
                revision INTEGER NOT NULL CHECK(typeof(revision) = 'integer' AND revision >= 0)
            )
            """)
        try db.run("INSERT INTO versioned_skill_catalog_revision(id, revision) VALUES (1, 0)")
        try db.execute("""
            CREATE VIRTUAL TABLE versioned_skill_search USING fts5(name, summary, tags, stack,
                tokenize = 'unicode61 remove_diacritics 2')
            """)
    }

    private static var triggerOwners: [(String, String)] {
        immutableTables.flatMap { table in [("\(table)_immutable_update", table), ("\(table)_immutable_delete", table)] }
            + [
                ("versioned_skill_guide_unique_insert", "versioned_skill_guide"),
                ("versioned_skill_body_unique_insert", "versioned_skill_body"),
                ("versioned_skill_edition_owner", "versioned_skill_edition"),
                ("versioned_skill_verification_owner", "versioned_skill_verification"),
                ("versioned_skill_head_owner_insert", "versioned_skill_head"),
                ("versioned_skill_head_owner_update", "versioned_skill_head"),
                ("versioned_skill_head_ai", "versioned_skill_head"),
                ("versioned_skill_head_au", "versioned_skill_head"),
                ("versioned_skill_head_ad", "versioned_skill_head"),
                ("versioned_skill_edition_revision", "versioned_skill_edition"),
                ("versioned_skill_verification_revision", "versioned_skill_verification")
            ]
    }

    /// - Input: catalog initialization's private transaction connection.
    /// - Output: exact ownership, append-only history and current metadata indexing.
    /// - What: heads and verification receipts cannot borrow a foreign edition,
    ///   even on connections where foreign_keys was not enabled.
    /// - Dependencies: SQLite triggers and the single revision row.
    private static func createTriggers(on db: Connection) throws {
        try createHistoryTriggers(on: db)
        try createOwnershipTriggers(on: db)
        try createSearchTriggers(on: db)
    }

    /// - Input: the catalog transaction connection.
    /// - Output: append-only immutable history triggers.
    /// - What: typed importer reuses existing exact rows, never REPLACE.
    /// - Dependencies: fixed history table names.
    private static func createHistoryTriggers(on db: Connection) throws {
        for table in immutableTables {
            for operation in ["UPDATE", "DELETE"] {
                try db.execute("""
                    CREATE TRIGGER \(table)_immutable_\(operation.lowercased()) BEFORE \(operation) ON \(table)
                    BEGIN SELECT RAISE(ABORT, 'immutable catalog history'); END
                    """)
            }
        }
        try db.execute("""
            CREATE TRIGGER versioned_skill_guide_unique_insert BEFORE INSERT ON versioned_skill_guide
            WHEN EXISTS(SELECT 1 FROM versioned_skill_guide WHERE guide_id = NEW.guide_id COLLATE BINARY)
            BEGIN SELECT RAISE(ABORT, 'catalog guide already exists'); END
            """)
        try db.execute("""
            CREATE TRIGGER versioned_skill_body_unique_insert BEFORE INSERT ON versioned_skill_body
            WHEN EXISTS(SELECT 1 FROM versioned_skill_body WHERE body_sha256 = NEW.body_sha256 COLLATE BINARY)
            BEGIN SELECT RAISE(ABORT, 'catalog body already exists'); END
            """)
    }

    /// - Input: the catalog transaction connection.
    /// - Output: exact edition, body, head and verification ownership.
    /// - What: rejects cross-guide links before inserting or reselecting.
    /// - Dependencies: SQLite before-write triggers.
    private static func createOwnershipTriggers(on db: Connection) throws {
        try db.execute("""
            CREATE TRIGGER versioned_skill_edition_owner BEFORE INSERT ON versioned_skill_edition
            WHEN NOT EXISTS(SELECT 1 FROM versioned_skill_guide WHERE guide_id = NEW.guide_id COLLATE BINARY)
                OR (NEW.body_sha256 IS NOT NULL AND NOT EXISTS(
                    SELECT 1 FROM versioned_skill_body WHERE body_sha256 = NEW.body_sha256 COLLATE BINARY))
                OR EXISTS(SELECT 1 FROM versioned_skill_edition WHERE edition_id = NEW.edition_id
                    OR (guide_id = NEW.guide_id COLLATE BINARY AND version_label = NEW.version_label COLLATE BINARY)
                    OR (source_origin = NEW.source_origin COLLATE BINARY AND source_locator = NEW.source_locator COLLATE BINARY
                        AND source_revision = NEW.source_revision COLLATE BINARY))
            BEGIN SELECT RAISE(ABORT, 'unknown owner or existing catalog edition'); END
            """)
        try db.execute("""
            CREATE TRIGGER versioned_skill_verification_owner BEFORE INSERT ON versioned_skill_verification
            WHEN NOT EXISTS(SELECT 1 FROM versioned_skill_edition
                WHERE edition_id = NEW.edition_id AND body_sha256 = NEW.body_sha256 COLLATE BINARY)
                OR EXISTS(SELECT 1 FROM versioned_skill_verification WHERE verification_id = NEW.verification_id)
            BEGIN SELECT RAISE(ABORT, 'verification owner mismatch or existing receipt'); END
            """)
        for operation in ["INSERT", "UPDATE"] {
            let existingOrRebound = operation == "UPDATE"
                ? "NEW.guide_id COLLATE BINARY IS NOT OLD.guide_id COLLATE BINARY OR "
                : "EXISTS(SELECT 1 FROM versioned_skill_head WHERE guide_id = NEW.guide_id COLLATE BINARY OR edition_id = NEW.edition_id) OR "

            try db.execute("""
                CREATE TRIGGER versioned_skill_head_owner_\(operation.lowercased()) BEFORE \(operation) ON versioned_skill_head
                WHEN \(existingOrRebound)NOT EXISTS(SELECT 1 FROM versioned_skill_edition
                    WHERE edition_id = NEW.edition_id AND guide_id = NEW.guide_id COLLATE BINARY)
                BEGIN SELECT RAISE(ABORT, 'catalog head edition mismatch'); END
                """)
        }
    }

    /// - Input: the catalog transaction connection.
    /// - Output: current FTS metadata and revision remain atomic with changes.
    /// - What: indexing observes only explicit selected heads, never guide bodies.
    /// - Dependencies: guide metadata, FTS5 and revision row.
    private static func createSearchTriggers(on db: Connection) throws {
        let indexHead = """
            INSERT INTO versioned_skill_search(rowid, name, summary, tags, stack)
            SELECT edition_id, name, summary, tags, stack FROM versioned_skill_edition
            WHERE edition_id = NEW.edition_id AND guide_id = NEW.guide_id COLLATE BINARY;
            """
        let bump = """
            UPDATE versioned_skill_catalog_revision SET revision = revision + 1 WHERE id = 1;
            SELECT CASE WHEN changes() != 1 THEN RAISE(ABORT, 'catalog revision missing') END;
            """
        try db.execute("""
            CREATE TRIGGER versioned_skill_head_ai AFTER INSERT ON versioned_skill_head BEGIN
                \(indexHead)
                \(bump)
            END
            """)
        try db.execute("""
            CREATE TRIGGER versioned_skill_head_au AFTER UPDATE ON versioned_skill_head
            WHEN NEW.edition_id IS NOT OLD.edition_id
            BEGIN
                DELETE FROM versioned_skill_search WHERE rowid = OLD.edition_id;
                \(indexHead)
                \(bump)
            END
            """)
        try db.execute("""
            CREATE TRIGGER versioned_skill_head_ad AFTER DELETE ON versioned_skill_head BEGIN
                DELETE FROM versioned_skill_search WHERE rowid = OLD.edition_id;
                \(bump)
            END
            """)
        for table in ["versioned_skill_edition", "versioned_skill_verification"] {
            try db.execute("""
                CREATE TRIGGER \(table)_revision AFTER INSERT ON \(table) BEGIN
                    \(bump)
                END
                """)
        }
    }

    /// - Input: a fixed schema identifier, byte ceiling and null/empty policy.
    /// - Output: the matching literal SQLite column definition.
    /// - What: enforces stored bytes and type; caller data is never interpolated.
    /// - Dependencies: SQLite BINARY collation and BLOB byte length.
    private static func field(_ name: String, limit: Int, optional: Bool = false, allowEmpty: Bool = false) -> String {
        "\(name) TEXT COLLATE BINARY \(optional ? "" : "NOT NULL") CHECK(" +
            (optional ? "\(name) IS NULL OR " : "") +
            "(typeof(\(name)) = 'text' AND length(CAST(\(name) AS BLOB)) BETWEEN \(allowEmpty ? 0 : 1) AND \(limit)" +
            " AND instr(\(name), char(0)) = 0))"
    }

    /// - Input: one fixed metadata array schema identifier.
    /// - Output: a bounded JSON array column declaration.
    /// - What: SQL checks array shape, the typed writer checks literal elements.
    /// - Dependencies: SQLite JSON1 and field definition.
    private static func arrayField(_ name: String, limit: Int, optional: Bool = false) -> String {
        field(name, limit: limit, optional: optional) + " CHECK(" +
            (optional ? "\(name) IS NULL OR " : "") +
            "CASE WHEN json_valid(\(name)) THEN json_type(\(name)) = 'array' " +
            "AND json_array_length(\(name)) <= \(Limits.maxMetadataItems) ELSE 0 END)"
    }

    /// - Input: one fixed body digest schema identifier.
    /// - Output: a literal lowercase SHA-256 column.
    /// - What: checks the label shape; hash verification uses exact supplied bytes.
    /// - Dependencies: SQLite GLOB and field definition.
    private static func digestField(_ name: String, optional: Bool = false) -> String {
        field(name, limit: 64, optional: optional) + " CHECK(" +
            (optional ? "\(name) IS NULL OR " : "") +
            "(length(\(name)) = 64 AND \(name) NOT GLOB '*[^0-9a-f]*'))"
    }

    /// - Input: one fixed timestamp schema identifier.
    /// - Output: a finite representable UTC seconds column.
    /// - What: no automatic timestamp or synthetic observed evidence.
    /// - Dependencies: SQLite numeric bounds.
    private static func timestamp(_ name: String) -> String {
        "\(name) REAL NOT NULL CHECK(typeof(\(name)) IN ('real', 'integer')" +
            " AND \(name) BETWEEN -62135596800.0 AND 253402300799.0)"
    }
}
