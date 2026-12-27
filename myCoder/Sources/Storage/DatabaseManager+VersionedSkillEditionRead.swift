import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: explicitly selected edition/guide and exact digest from its metadata.
    /// - Output: one local immutable body and that edition's recorded verification rows.
    /// - What: load only the chosen bounded bytes, validate hash and strict UTF-8.
    ///   No installation, tool call, source fetch or model-context mutation.
    /// - Dependencies: exact owner, digest, licensed saved body and read generation.
    package func readVersionedSkillEditionBody(guideID: String, editionID: Int64, expectedDigest: String,
                                                expectedGeneration: DatabaseStartupReadReceipt) throws -> VersionedSkillEditionBody? {
        guard editionID > 0,
              VersionedSkillCatalogIdentity.validIdentifier(guideID, maxBytes: VersionedSkillCatalogLimits.identityBytes),
              VersionedSkillCatalogIdentity.validDigest(expectedDigest),
              let db, preparedReceipt(for: db) == expectedGeneration else { return nil }
        var result: VersionedSkillEditionBody?
        try db.transaction(.deferred) {
            guard let revision = try VersionedSkillSearchSQL.revision(db),
                  let metadata = try Self.versionedSkillEditionMetadata(db, guideID: guideID,
                editionID: editionID, expectedDigest: expectedDigest),
                  let body = try Self.versionedSkillChosenBody(db, guideID: guideID, editionID: editionID,
                                                             expectedDigest: expectedDigest) else { return }
            let verification = try Self.versionedSkillRecordedVerifications(db, editionID: editionID, digest: expectedDigest)
            result = .init(edition: metadata, markdown: body.markdown, bodySHA256: expectedDigest,
                licenseNotice: body.licenseNotice, verifications: verification.rows, hasMoreVerifications: verification.hasMore,
                hasInvalidVerificationRecords: verification.hasInvalid, generation: expectedGeneration, catalogRevision: revision)
        }
        return preparedReceipt(for: db) == expectedGeneration ? result : nil
    }

    /// - Input: exact selected edition owner and digest.
    /// - Output: its bounded metadata, independent of the current head pointer.
    /// - What: a selected historical edition stays historical; no latest-version substitution.
    /// - Dependencies: fixed metadata projection and binary database identity.
    private static func versionedSkillEditionMetadata(_ db: Connection, guideID: String, editionID: Int64,
                                                      expectedDigest: String) throws -> VersionedSkillSearchHit? {
        var conditions = VersionedSkillSearchSQL.metadataConditions
        conditions += ["e.guide_id COLLATE BINARY=?", "e.edition_id=?", "e.body_sha256 COLLATE BINARY=?"]
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT \(VersionedSkillSearchSQL.projection(ranked: false)) FROM versioned_skill_edition e
            \(VersionedSkillSearchSQL.historyHeadJoin) \(VersionedSkillSearchSQL.bodyMetadataJoin)
            WHERE \(conditions.joined(separator: " AND ")) LIMIT 2
            """, [guideID, editionID, expectedDigest]))
        guard rows.count == 1, let raw = rows.first, let hit = VersionedSkillSearchSQL.decode(raw),
              hit.guideID.utf8.elementsEqual(guideID.utf8), hit.editionID == editionID,
              hit.bodySHA256 == expectedDigest else { return nil }
        return hit
    }

    /// - Input: one exact selected licensed edition and its expected digest.
    /// - Output: verified immutable markdown bytes as text and the actual license notice.
    /// - What: enforce SQL size cap before allocation and validate body identity.
    /// - Dependencies: SQLite BLOB, SHA-256 and strict body validation.
    private static func versionedSkillChosenBody(_ db: Connection, guideID: String, editionID: Int64,
                                                expectedDigest: String) throws -> (markdown: String, licenseNotice: String)? {
        typealias Limits = VersionedSkillCatalogLimits
        typealias Identity = VersionedSkillCatalogIdentity
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT b.byte_count,
              CASE WHEN typeof(b.markdown_utf8)='blob' AND typeof(b.byte_count)='integer'
                AND b.byte_count BETWEEN 1 AND \(Limits.bodyBytes)
                AND length(b.markdown_utf8)=b.byte_count THEN b.markdown_utf8 END,
              CASE WHEN typeof(e.license_notice)='text' AND length(CAST(e.license_notice AS BLOB))<=\(Limits.licenseNoticeBytes)
                THEN CAST(e.license_notice AS BLOB) END
            FROM versioned_skill_edition e
            JOIN versioned_skill_body b ON b.body_sha256 COLLATE BINARY=e.body_sha256 COLLATE BINARY
            WHERE e.guide_id COLLATE BINARY=? AND e.edition_id=? AND e.body_sha256 COLLATE BINARY=? LIMIT 2
            """, [guideID, editionID, expectedDigest]))
        guard rows.count == 1, let row = rows.first,
              let count = row[0] as? Int64, let blob = row[1] as? Blob,
              count == Int64(blob.bytes.count), (1...Int64(Limits.bodyBytes)).contains(count),
              let notice = VersionedSkillSearchSQL.text(row[2]),
              VersionedSkillSearchSQL.validBodyLicenseNotice(notice)
        else { return nil }
        let bytes = Data(blob.bytes)
        guard Identity.validBody(bytes), Identity.digest(bytes) == expectedDigest,
              let markdown = String(data: bytes, encoding: .utf8), markdown.utf8.elementsEqual(bytes) else { return nil }
        return (markdown, notice)
    }

    /// - Input: exact immutable edition+body digest.
    /// - Output: bounded separately recorded verification facts and explicit omission flags.
    /// - What: never perform a check, infer compatibility or substitute another edition.
    /// - Dependencies: exact verification ownership, UTC and read-only projection.
    private static func versionedSkillRecordedVerifications(_ db: Connection, editionID: Int64, digest: String)
        throws -> (rows: [VersionedSkillVerification], hasMore: Bool, hasInvalid: Bool) {
        typealias Limits = VersionedSkillCatalogLimits
        let limit = Limits.maxHistoryResults
        let raw = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT verification_id,
              CASE WHEN typeof(check_kind)='text' AND length(CAST(check_kind AS BLOB))<=\(Limits.identityBytes)
                  THEN CAST(check_kind AS BLOB) END,
              CASE WHEN typeof(environment)='text' AND length(CAST(environment AS BLOB))<=\(Limits.sourceBytes)
                  THEN CAST(environment AS BLOB) END,
              CASE WHEN typeof(outcome)='text' AND length(CAST(outcome AS BLOB))<=32 THEN CAST(outcome AS BLOB) END,
              observed_at,
              CASE WHEN typeof(detail)='text' AND length(CAST(detail AS BLOB))<=\(Limits.summaryBytes)
                  THEN CAST(detail AS BLOB) END
            FROM versioned_skill_verification
            WHERE edition_id=? AND body_sha256 COLLATE BINARY=?
            ORDER BY verification_id DESC LIMIT ?
            """, [editionID, digest, Int64(limit + 1)]))
        let bounded = raw.prefix(limit)
        let rows = bounded.compactMap(Self.decodeVersionedSkillVerification)
        return (rows, raw.count > limit, rows.count != bounded.count)
    }

    /// - Input: a bounded recorded verification row.
    /// - Output: typed fact only for valid known status and exact text/date fields.
    /// - What: malformed status is unknown evidence, not a passed test.
    /// - Dependencies: shared strict catalog metadata validation.
    private static func decodeVersionedSkillVerification(_ raw: [Binding?]) -> VersionedSkillVerification? {
        typealias Limits = VersionedSkillCatalogLimits
        typealias Identity = VersionedSkillCatalogIdentity
        guard raw.count == 6, let id = raw[0] as? Int64, id > 0,
              let kind = VersionedSkillSearchSQL.text(raw[1]),
              Identity.validIdentifier(kind, maxBytes: Limits.identityBytes),
              let environment = VersionedSkillSearchSQL.text(raw[2]),
              Identity.validText(environment, maxBytes: Limits.sourceBytes, allowEmpty: false),
              let outcome = VersionedSkillSearchSQL.text(raw[3]),
              ["passed", "failed", "inconclusive"].contains(outcome),
              let observed = VersionedSkillSearchSQL.numeric(raw[4]), Identity.validTimestamp(Date(timeIntervalSince1970: observed)),
              let detail = VersionedSkillSearchSQL.text(raw[5]),
              Identity.validText(detail, maxBytes: Limits.summaryBytes, allowEmpty: true) else { return nil }
        return .init(verificationID: id, checkKind: kind, environment: environment, outcome: outcome,
                     observedAt: Date(timeIntervalSince1970: observed), detail: detail)
    }
}
