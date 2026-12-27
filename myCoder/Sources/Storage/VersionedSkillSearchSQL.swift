import Foundation
import SQLite

/// Fixed SQL fragments for passive versioned catalog metadata. User values are
/// always bindings; no user input is used as a column or SQL fragment.
enum VersionedSkillSearchSQL {
    typealias Limits = VersionedSkillCatalogLimits
    typealias Identity = VersionedSkillCatalogIdentity

    static let headJoin = """
        JOIN versioned_skill_head h ON h.edition_id=e.edition_id
          AND h.guide_id COLLATE BINARY=e.guide_id COLLATE BINARY
        """
    static let historyHeadJoin = """
        LEFT JOIN versioned_skill_head h ON h.guide_id COLLATE BINARY=e.guide_id COLLATE BINARY
        """
    // Only digest/byte_count from this table are allowed in search results.
    static let bodyMetadataJoin = """
        LEFT JOIN versioned_skill_body b ON b.body_sha256 COLLATE BINARY=e.body_sha256 COLLATE BINARY
        """
    static let rankExpression = "bm25(versioned_skill_search, 8.0, 3.0, 2.0, 2.0)"

    /// - Input: whether the fixed statement contains the FTS table.
    /// - Output: bounded metadata projection with optional lexical score.
    /// - What: exclude actual body bytes, license notices and verification rows.
    /// - Dependencies: fixed edition/head/body-metadata column names.
    static func projection(ranked: Bool) -> String {
        """
        e.edition_id, CAST(e.guide_id AS BLOB), CAST(e.version_label AS BLOB),
        CAST(e.source_origin AS BLOB), CAST(e.source_locator AS BLOB), CAST(e.source_revision AS BLOB),
        CAST(e.license_id AS BLOB), CAST(e.author_declared AS BLOB), CAST(e.name AS BLOB),
        CAST(e.summary AS BLOB), CAST(e.category AS BLOB), CAST(e.tags AS BLOB),
        CAST(e.stack AS BLOB), CAST(e.declared_requirements AS BLOB), CAST(e.body_sha256 AS BLOB),
        e.imported_at, CASE WHEN h.edition_id=e.edition_id THEN 1 ELSE 0 END,
        \(ranked ? rankExpression : "NULL") AS lexical_rank
        """
    }

    /// - Input: fixed metadata resource limits.
    /// - Output: SQL filters before any BLOB allocation or result limit.
    /// - What: refuse damaged oversized required/optional fields and dangling body
    ///   digests. Body bytes and license notice are never selected by this check.
    /// - Dependencies: schema field sizes and exact body metadata join.
    static var metadataConditions: [String] {
        var clauses = ["typeof(e.edition_id)='integer' AND e.edition_id>0"]
        let required: [(String, Int)] = [
            ("guide_id", Limits.identityBytes), ("version_label", Limits.identityBytes),
            ("source_origin", Limits.sourceBytes), ("source_locator", Limits.sourceBytes),
            ("source_revision", Limits.identityBytes), ("name", Limits.nameBytes),
            ("summary", Limits.summaryBytes), ("category", Limits.identityBytes), ("tags", Limits.tagStackBytes)
        ]
        let optional: [(String, Int)] = [
            ("license_id", Limits.identityBytes), ("author_declared", Limits.identityBytes),
            ("stack", Limits.tagStackBytes), ("declared_requirements", Limits.requirementsBytes)
        ]
        clauses += required.map { boundedText($0.0, maxBytes: $0.1, nullable: false) }
        clauses += optional.map { boundedText($0.0, maxBytes: $0.1, nullable: true) }
        clauses.append("typeof(e.imported_at) IN ('integer','real')")
        clauses.append("""
            (e.body_sha256 IS NULL OR (
             typeof(e.body_sha256)='text' AND length(CAST(e.body_sha256 AS BLOB))=64
             AND b.body_sha256 COLLATE BINARY=e.body_sha256 COLLATE BINARY
             AND typeof(b.byte_count)='integer' AND b.byte_count BETWEEN 1 AND \(Limits.bodyBytes)
             AND e.license_id IS NOT NULL))
            """)
        return clauses
    }

    /// - Input: fixed private column name, size ceiling and nullability.
    /// - Output: static SQL predicate for bounded TEXT metadata.
    /// - What: names come only from the fixed lists above, never user input.
    /// - Dependencies: SQLite typeof, length and BLOB byte count.
    private static func boundedText(_ column: String, maxBytes: Int, nullable: Bool) -> String {
        let predicate = "typeof(e.\(column))='text' AND length(CAST(e.\(column) AS BLOB))<=\(maxBytes)"
        return nullable ? "(e.\(column) IS NULL OR (\(predicate)))" : "(\(predicate))"
    }

    /// - Input: one of the two fixed JSON array columns.
    /// - Output: guarded exact-text membership predicate with a bound value.
    /// - What: no JSON evaluation of malformed or oversized data.
    /// - Dependencies: SQLite JSON1 and exact binary comparison.
    static func exactTagPredicate(isStack: Bool) -> String {
        let column = isStack ? "stack" : "tags"
        return """
        EXISTS (SELECT 1 FROM json_each(
          CASE WHEN typeof(e.\(column))='text' AND length(CAST(e.\(column) AS BLOB))<=\(Limits.tagStackBytes)
            THEN CASE WHEN json_valid(e.\(column)) THEN
              CASE WHEN json_type(e.\(column))='array' THEN e.\(column) ELSE '[]' END
              ELSE '[]' END ELSE '[]' END) AS tag
          WHERE tag.type='text' AND tag.value COLLATE BINARY=?)
        """
    }

    /// - Input: a bounded metadata row from a fixed projection.
    /// - Output: exact decoded metadata or nil when damaged.
    /// - What: explicit unknown fields stay nil; never infer a version or license.
    /// - Dependencies: strict UTF-8, declared array decoder and schema identities.
    static func decode(_ row: [Binding?]) -> VersionedSkillSearchHit? {
        guard row.count == 18, let editionID = row[0] as? Int64, editionID > 0,
              let guideID = text(row[1]), Identity.validIdentifier(guideID, maxBytes: Limits.identityBytes),
              let version = text(row[2]), Identity.validIdentifier(version, maxBytes: Limits.identityBytes),
              let origin = text(row[3]), validSourceLabel(origin, isOrigin: true),
              let locator = text(row[4]), validSourceLabel(locator, isOrigin: false),
              let revision = text(row[5]), Identity.validIdentifier(revision, maxBytes: Limits.identityBytes),
              !["latest", "main", "master", "head", "current", "stable"].contains(revision.lowercased()),
              let name = text(row[8]), Identity.validText(name, maxBytes: Limits.nameBytes, allowEmpty: false),
              let summary = text(row[9]), Identity.validText(summary, maxBytes: Limits.summaryBytes, allowEmpty: false),
              let category = text(row[10]), Identity.validIdentifier(category, maxBytes: Limits.identityBytes),
              let rawTags = text(row[11]), let tags = Identity.decodedMetadata(rawTags, maxBytes: Limits.tagStackBytes),
              let imported = numeric(row[15]), Identity.validTimestamp(Date(timeIntervalSince1970: imported)),
              let current = row[16] as? Int64, current == 0 || current == 1 else { return nil }
        let license = text(row[6])
        let author = text(row[7])
        let stack = text(row[12]).flatMap { Identity.decodedMetadata($0, maxBytes: Limits.tagStackBytes) }
        let requirements = text(row[13]).flatMap { Identity.decodedMetadata($0, maxBytes: Limits.requirementsBytes) }
        let digest = text(row[14])
        let rank = numeric(row[17])
        guard row[6] == nil || license.map({ Identity.validIdentifier($0, maxBytes: Limits.identityBytes) }) == true,
              row[7] == nil || author.map({ Identity.validText($0, maxBytes: Limits.identityBytes, allowEmpty: false) }) == true,
              row[12] == nil || stack != nil, row[13] == nil || requirements != nil,
              row[14] == nil || (digest.map(Identity.validDigest) == true && license.map(validBodyLicenseID) == true),
              row[17] == nil || rank?.isFinite == true else { return nil }
        return .init(editionID: editionID, guideID: guideID, versionLabel: version, sourceOrigin: origin,
            sourceLocator: locator, sourceRevision: revision, licenseID: license, authorDeclared: author,
            name: name, summary: summary, category: category, tags: tags, stack: stack,
            declaredRequirements: requirements, bodySHA256: digest, importedAt: Date(timeIntervalSince1970: imported),
            isCurrent: current == 1, rank: rank)
    }

    /// - Input: literal stored source origin or locator.
    /// - Output: true only for inert symbolic labels or absolute credential-free URLs.
    /// - What: mirror reviewed import restrictions even for damaged SQL rows.
    ///   Symbolic bundle selectors remain literal; no URL is opened.
    /// - Dependencies: strict byte-preserving identifier and URLComponents.
    private static func validSourceLabel(_ value: String, isOrigin: Bool) -> Bool {
        guard Identity.validIdentifier(value, maxBytes: Limits.sourceBytes),
              !isOrigin || (!value.contains("?") && !value.contains("#")) else { return false }
        let prefix = value.lowercased()
        let urlSchemes = ["http:", "https:", "ftp:", "sftp:", "ssh:", "file:"]
        guard value.contains("://") || urlSchemes.contains(where: { prefix.hasPrefix($0) }) else { return true }
        guard let components = URLComponents(string: value), let scheme = components.scheme,
              components.percentEncodedUser == nil, components.percentEncodedPassword == nil,
              components.percentEncodedQuery == nil, components.percentEncodedFragment == nil else { return false }
        if scheme.lowercased() == "file" { return !components.path.isEmpty }
        return components.host?.isEmpty == false
    }

    /// Stored placeholders are not actual license declarations for a body.
    private static let licensePlaceholders = ["unknown", "noassertion", "none", "unlicensed", "n/a"]

    /// - Input: the saved body license label.
    /// - Output: true if bounded, nonempty and not a known placeholder.
    /// - What: check recorded declaration shape, not independent legal rights.
    /// - Dependencies: exact identifier and licensePlaceholders.
    static func validBodyLicenseID(_ license: String) -> Bool {
        Identity.validIdentifier(license, maxBytes: Limits.identityBytes)
            && !licensePlaceholders.contains(license.lowercased())
    }

    /// - Input: the explicitly selected body's saved license notice.
    /// - Output: true for bounded nonempty text other than a placeholder.
    /// - What: do not treat absent/unknown text as an actual notice.
    /// - Dependencies: validText, byte limit and licensePlaceholders.
    static func validBodyLicenseNotice(_ notice: String) -> Bool {
        Identity.validText(notice, maxBytes: Limits.licenseNoticeBytes, allowEmpty: false)
            && !licensePlaceholders.contains(notice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// - Input: SQLite binding from a BLOB-projected TEXT column.
    /// - Output: byte-exact UTF-8 or nil for invalid or NUL-bearing text.
    /// - What: avoid SQLite.swift C-string truncation.
    /// - Dependencies: SQLite Blob and strict Foundation UTF-8 decoding.
    static func text(_ value: Binding?) -> String? {
        guard let blob = value as? Blob, let result = String(bytes: blob.bytes, encoding: .utf8),
              result.utf8.elementsEqual(blob.bytes), !result.utf8.contains(0) else { return nil }
        return result
    }

    /// - Input: SQLite INTEGER or REAL binding.
    /// - Output: finite Double value or nil for unsupported data.
    /// - What: convert numeric timestamps/ranks, not exact integer identities.
    /// - Dependencies: SQLite binding types and finite Double.
    static func numeric(_ value: Binding?) -> Double? {
        if let real = value as? Double { return real.isFinite ? real : nil }
        if let integer = value as? Int64 { return Double(integer) }
        return nil
    }

    /// - Input: read transaction on the current generation.
    /// - Output: exact database catalog revision, not connection row changes.
    /// - What: invalid or missing revision prevents an honest page cursor.
    /// - Dependencies: schema-owned revision row.
    static func revision(_ db: Connection) throws -> Int64? {
        guard let value = try db.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64,
              value >= 0 else { return nil }
        return value
    }
}
