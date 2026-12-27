import Foundation
import SQLite

/// Explicitly supplied evidence about a particular stored edition/body.
/// This records an observation, not an automatic validation of the guide,
/// an upstream author's identity, or a guarantee of compatibility.
package struct VersionedSkillVerificationObservation: Sendable {
    package enum Outcome: String, Sendable { case passed, failed, inconclusive }
    package let editionID: Int64
    package let expectedBodySHA256: String
    package let checkKind: String
    package let environment: String
    package let outcome: Outcome
    package let observedAt: Date
    package let detail: String

    /// - Input: exact edition/digest and independently supplied check facts.
    /// - Output: a proposed local evidence record (no check executed).
    /// - What: preserves the observer's supplied result and limitations.
    /// - Dependencies: none.
    package init(editionID: Int64, expectedBodySHA256: String, checkKind: String, environment: String,
                 outcome: Outcome, observedAt: Date, detail: String) {
        self.editionID = editionID
        self.expectedBodySHA256 = expectedBodySHA256
        self.checkKind = checkKind
        self.environment = environment
        self.outcome = outcome
        self.observedAt = observedAt
        self.detail = detail
    }

    fileprivate var bindings: [Binding?] {
        [editionID, expectedBodySHA256, checkKind, environment, outcome.rawValue, observedAt.timeIntervalSince1970, detail]
    }
}

extension DatabaseManager {
    /// - Input: supplied observation for one immutable stored body and expected database generation.
    /// - Output: exact existing or newly inserted verification ID.
    /// - What: verifies the referenced bytes only; no code, guide content, network or compatibility tests run.
    /// - Dependencies: bounded body validation, exact edition/digest, immediate transaction.
    package func recordVersionedSkillVerification(
        _ observation: VersionedSkillVerificationObservation, expectedGeneration: DatabaseStartupReadReceipt
    ) throws -> Int64 {
        guard Self.validSkillObservation(observation) else { throw VersionedSkillImportError.invalidVerification }
        return try lifecycleLock.withLock {
            guard let connection = db, preparedReceipt(for: connection) == expectedGeneration else {
                throw VersionedSkillImportError.staleGeneration
            }
            var result: Int64?
            try connection.transaction(.immediate) {
                guard try Self.exactVerificationBody(connection, observation) else {
                    throw VersionedSkillImportError.invalidVerification
                }
                result = try Self.exactSkillObservationID(connection, observation)
                if result == nil {
                    try connection.run("""
                        INSERT INTO main.versioned_skill_verification(
                          edition_id,body_sha256,check_kind,environment,outcome,observed_at,detail)
                        VALUES (?,?,?,?,?,?,?)
                        """, observation.bindings)
                    guard connection.changes == 1 else { throw VersionedSkillImportError.writeFailed }
                    result = try Self.exactSkillObservationID(connection, observation)
                }
                guard result != nil else { throw VersionedSkillImportError.writeFailed }
                guard preparedReceipt(for: connection) == expectedGeneration else {
                    throw VersionedSkillImportError.staleGeneration
                }
            }
            guard let result else { throw VersionedSkillImportError.writeFailed }
            return result
        }
    }

    /// - Input: supplied exact observation metadata.
    /// - Output: bounded valid declared evidence fields, no inferred result.
    /// - What: rejects malformed, oversized or blank records.
    /// - Dependencies: shared schema limits and validation.
    private static func validSkillObservation(_ value: VersionedSkillVerificationObservation) -> Bool {
        typealias Identity = VersionedSkillCatalogIdentity
        typealias Limits = VersionedSkillCatalogLimits
        return value.editionID > 0 && Identity.validDigest(value.expectedBodySHA256)
            && Identity.validIdentifier(value.checkKind)
            && Identity.validText(value.environment, maxBytes: Limits.sourceBytes)
            && Identity.validTimestamp(value.observedAt)
            && Identity.validText(value.detail, maxBytes: Limits.summaryBytes)
    }

    /// - Input: actual persisted edition/digest and bounded selected content.
    /// - Output: true only if the body still matches the given digest exactly.
    /// - What: no broader catalog scan; refuses missing reference-only or corrupt bodies.
    /// - Dependencies: explicit SQLite size/type bounds and SHA-256.
    private static func exactVerificationBody(_ db: Connection, _ observation: VersionedSkillVerificationObservation)
        throws -> Bool {
        let statement = try db.prepare("""
            SELECT b.markdown_utf8, b.byte_count
            FROM main.versioned_skill_edition e JOIN main.versioned_skill_body b
              ON e.body_sha256=b.body_sha256 COLLATE BINARY
            WHERE e.edition_id=? AND e.body_sha256=? COLLATE BINARY
              AND typeof(b.markdown_utf8)='blob' AND length(b.markdown_utf8) BETWEEN 1 AND ?
              AND b.byte_count=length(b.markdown_utf8) LIMIT 1
            """, [observation.editionID, observation.expectedBodySHA256, Int64(VersionedSkillCatalogLimits.bodyBytes)])
        guard let row = try statement.failableNext(), let blob = row[0] as? Blob,
              let storedSize = row[1] as? Int64, storedSize == Int64(blob.bytes.count) else { return false }
        let bytes = Data(blob.bytes)
        return VersionedSkillCatalogIdentity.validBody(bytes)
            && VersionedSkillCatalogIdentity.digest(bytes).utf8.elementsEqual(observation.expectedBodySHA256.utf8)
    }

    /// - Input: exact supplied observation binding.
    /// - Output: identical existing ID, or nil.
    /// - What: retrying the same observation does not expand evidence or change the revision.
    /// - Dependencies: binary text comparisons and exact stored UTC value.
    private static func exactSkillObservationID(_ db: Connection, _ value: VersionedSkillVerificationObservation) throws -> Int64? {
        try db.scalar("""
            SELECT verification_id FROM main.versioned_skill_verification
            WHERE edition_id=? AND body_sha256=? COLLATE BINARY AND check_kind=? COLLATE BINARY
              AND environment=? COLLATE BINARY AND outcome=? COLLATE BINARY
              AND observed_at=? AND detail=? COLLATE BINARY ORDER BY verification_id LIMIT 1
            """, value.bindings) as? Int64
    }
}
