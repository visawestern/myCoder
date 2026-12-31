import Foundation

/// Metadata-only predecessor checks usable by the raw no-follow SQLite backup
/// reader and the live migration transaction. Never opens a file or reads bodies.
enum RoutedV17LibraryBackupSQL {
    /// - Input: fixed schema identifiers from the owning library schema.
    /// - Output: an exact table-kind and ordered-column predicate.
    /// - What: reject missing, renamed or wrong-kind tables without enumerating their rows.
    /// - Dependencies: SQLite table-valued metadata pragmas.
    static func table(_ table: String, columns: [String], kind: String = "table") -> String {
        let name = quote(table)
        return """
            ((SELECT type FROM pragma_table_list(\(name)) WHERE schema='main' AND name=\(name))=\(quote(kind))
             AND (SELECT COUNT(*) FROM pragma_table_info(\(name),'main'))=\(columns.count)
             AND (SELECT group_concat(name,'|') FROM
                 (SELECT name FROM pragma_table_info(\(name),'main') ORDER BY cid))=\(quote(columns.joined(separator: "|"))) COLLATE BINARY)
            """
    }

    /// - Input: authoritative expected object name and owner table pairs.
    /// - Output: existence predicates for exactly those names and owner types.
    /// - What: mirrors existing startup structure checks without interpreting library rows.
    /// - Dependencies: main.sqlite_schema.
    static func objects(_ owners: [(String, String)], type: String) -> [String] {
        owners.map { name, table in
            "EXISTS(SELECT 1 FROM main.sqlite_schema WHERE type=\(quote(type)) AND name=\(quote(name)) AND tbl_name=\(quote(table)))"
        }
    }

    /// - Input: the existing catalog revision record.
    /// - Output: true only with a nonnegative integer revision.
    /// - What: a fixed single-row read, never a catalog scan.
    /// - Dependencies: the catalog's primary-key counter.
    static let catalogRevision = """
        EXISTS(SELECT 1 FROM main.versioned_skill_catalog_revision
               WHERE id=1 AND typeof(revision)='integer' AND revision>=0)
        """

    /// - Input: a fixed array of read-only SQL predicates.
    /// - Output: scalar 1 only when every predicate is true, also rejecting SQL NULL.
    /// - What: lets both connection implementations apply the identical shape policy.
    /// - Dependencies: SQLite CASE.
    static func scalar(_ clauses: [String]) -> String {
        "SELECT CASE WHEN " + clauses.map { "(\($0))" }.joined(separator: " AND ") + " THEN 1 ELSE 0 END"
    }

    /// - Input: existing v13 personal-note and v14 shelf metadata only.
    /// - Output: checks for the required projections and exact shelf epoch/revision.
    /// - What: no note body, hidden guide identifier or authored content is loaded.
    /// - Dependencies: fixed tables, the origin trigger and canonical uppercase UUID shape.
    static var ancillarySQL: String {
        scalar([
            table("personal_skill_note", columns: ["note_id", "stable_id", "revision", "title", "title_search", "body_utf8", "copy_origin"]),
            objects([("personal_skill_note_origin_immutable", "personal_skill_note")], type: "trigger")[0],
            table("versioned_skill_shelf_state", columns: ["id", "epoch", "revision"]),
            table("versioned_skill_shelf_hidden", columns: ["guide_id"]),
            """
            EXISTS(SELECT 1 FROM main.versioned_skill_shelf_state WHERE id=1
                   AND typeof(epoch)='text' AND length(CAST(epoch AS BLOB))=36
                   AND substr(epoch,9,1)='-' AND substr(epoch,14,1)='-'
                   AND substr(epoch,19,1)='-' AND substr(epoch,24,1)='-'
                   AND length(replace(epoch,'-',''))=32 AND replace(epoch,'-','') NOT GLOB '*[^0-9A-F]*'
                   AND typeof(revision)='integer' AND revision>=0)
            """
        ])
    }

    /// - Input: constant schema metadata or predetermined SQL literal.
    /// - Output: a valid escaped SQL string literal.
    /// - What: preserves exact UTF-8 spelling for structural comparisons.
    /// - Dependencies: Swift string replacement.
    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }
}
