import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: explicitly reviewed own notes and exact prepared catalog receipt.
    /// - Output: a committed immutable batch or a rollback.
    /// - What: stores separate editorial reference data only; no imported
    ///   commands, compatibility validation, settings, or active skill execution.
    /// - Dependencies: lifecycle lock, current catalog revision and exact edition.
    package func importReviewedOwnSkillReferenceNotes(
        _ notes: [VersionedSkillReferenceNoteInput], expectedGeneration: DatabaseStartupReadReceipt,
        expectedCatalogRevision: Int64
    ) throws -> VersionedSkillReferenceBatchReceipt {
        guard (1...VersionedSkillReferenceLimits.maximumImportBatch).contains(notes.count),
              expectedCatalogRevision >= 0 else { throw VersionedSkillReferenceError.invalidBatch }
        for (index, note) in notes.enumerated() where !note.isValid {
            throw VersionedSkillReferenceError.invalidNote(index: index)
        }
        return try lifecycleLock.withLock {
            guard let connection = db, preparedReceipt(for: connection) == expectedGeneration else {
                throw VersionedSkillReferenceError.staleGeneration
            }
            var receipts: [VersionedSkillReferenceNoteWriteReceipt] = []
            var revision = expectedCatalogRevision
            try connection.transaction(.immediate) {
                guard try Self.referenceCatalogRevision(connection) == expectedCatalogRevision else {
                    throw VersionedSkillReferenceError.staleCatalogRevision
                }
                for note in notes {
                    receipts.append(try Self.insertReviewedReferenceNote(connection, note))
                }
                guard preparedReceipt(for: connection) == expectedGeneration else {
                    throw VersionedSkillReferenceError.staleGeneration
                }
                revision = try Self.referenceCatalogRevision(connection)
            }
            return .init(notes: receipts, catalogRevision: revision)
        }
    }

    /// - Input: exact edition, expected prior note head, explicit replacement or withdrawal.
    /// - Output: the resulting catalog revision; notes remain immutable.
    /// - What: compares the prior pointer before changing it, never selects a newer note by itself.
    /// - Dependencies: same generation, exact catalog revision, note ownership.
    @discardableResult
    package func setReviewedSkillReferenceHead(
        target: VersionedSkillReferenceTarget, expectedCurrentNoteID: Int64?, selectedNoteID: Int64?,
        expectedGeneration: DatabaseStartupReadReceipt, expectedCatalogRevision: Int64
    ) throws -> Int64 {
        guard target.isValid, let editionID = target.editionID, expectedCatalogRevision >= 0,
              expectedCurrentNoteID.map({ $0 > 0 }) ?? true,
              selectedNoteID.map({ $0 > 0 }) ?? true else { throw VersionedSkillReferenceError.headConflict }
        return try lifecycleLock.withLock {
            guard let connection = db, preparedReceipt(for: connection) == expectedGeneration else {
                throw VersionedSkillReferenceError.staleGeneration
            }
            var revision = expectedCatalogRevision
            try connection.transaction(.immediate) {
                guard try Self.referenceCatalogRevision(connection) == expectedCatalogRevision else {
                    throw VersionedSkillReferenceError.staleCatalogRevision
                }
                guard try Self.existingReferenceEdition(connection, target) == editionID else {
                    throw VersionedSkillReferenceError.editionUnavailable
                }
                let current = try Self.currentReferenceHead(connection, editionID: editionID, digest: target.bodySHA256)
                guard current == expectedCurrentNoteID else { throw VersionedSkillReferenceError.headConflict }
                if let selectedNoteID {
                    guard try Self.validReferenceNoteForSelection(connection, target: target,
                            noteID: selectedNoteID, generation: expectedGeneration,
                            revision: expectedCatalogRevision) else {
                        throw VersionedSkillReferenceError.headConflict
                    }
                }
                if current != selectedNoteID {
                    try Self.changeReferenceHead(connection, editionID: editionID,
                                                 current: current, selected: selectedNoteID)
                }
                guard preparedReceipt(for: connection) == expectedGeneration else {
                    throw VersionedSkillReferenceError.staleGeneration
                }
                revision = try Self.referenceCatalogRevision(connection)
            }
            return revision
        }
    }

    /// - Input: one exact current edition and the source metadata query receipt.
    /// - Output: at most its current separately reviewed note, or unavailable.
    /// - What: one read snapshot checks actual catalog revision before
    ///   accessing note text. Never reads the imported body, searches other
    ///   guides, writes data or confers permission.
    /// - Dependencies: fixed current-edition and reference-head keys.
    package func readCurrentReviewedSkillReferenceNote(
        target: VersionedSkillReferenceTarget, expectedGeneration: DatabaseStartupReadReceipt,
        expectedCatalogRevision: Int64
    ) throws -> VersionedSkillReferenceNoteRead? {
        guard target.isValid, let editionID = target.editionID, expectedCatalogRevision >= 0,
              let connection = db, preparedReceipt(for: connection) == expectedGeneration else { return nil }
        var result: VersionedSkillReferenceNoteRead?
        try connection.transaction(.deferred) {
            guard try Self.referenceCatalogRevision(connection) == expectedCatalogRevision,
                  try Self.existingReferenceEdition(connection, target) == editionID else { return }
            // Both actual heads must still point to the exact proposed edition and note.
            // No body or summary column is projected in this reader.
            let statement = try connection.prepare("""
                SELECT n.note_id, CAST(n.editorial_id AS BLOB), CAST(n.editorial_source AS BLOB),
                       CAST(n.reviewer_declared AS BLOB), n.reviewed_at, CAST(n.note_sha256 AS BLOB), n.note_utf8
                FROM main.versioned_skill_head e
                JOIN main.versioned_skill_reference_head h ON h.edition_id=e.edition_id
                JOIN main.versioned_skill_reference_note n ON n.edition_id=h.edition_id AND n.note_id=h.note_id
                WHERE e.guide_id=? COLLATE BINARY AND e.edition_id=? AND n.body_sha256=? COLLATE BINARY
                  AND typeof(n.editorial_id)='text' AND typeof(n.editorial_source)='text'
                  AND typeof(n.reviewer_declared)='text' AND typeof(n.note_sha256)='text'
                  AND typeof(n.reviewed_at) IN ('real','integer') AND typeof(n.note_utf8)='blob'
                  AND length(CAST(n.editorial_id AS BLOB))=36 AND length(CAST(n.note_sha256 AS BLOB))=64
                  AND length(CAST(n.editorial_source AS BLOB)) BETWEEN 1 AND ?
                  AND length(CAST(n.reviewer_declared AS BLOB)) BETWEEN 1 AND ?
                  AND length(n.note_utf8) BETWEEN 1 AND ?
                LIMIT 2
                """, [target.guideID, editionID, target.bodySHA256, Int64(VersionedSkillCatalogLimits.sourceBytes),
                       Int64(VersionedSkillCatalogLimits.identityBytes), Int64(VersionedSkillReferenceLimits.maximumNoteBytes)])
            let rows = try SQLiteSafeQuery.rows(statement)
            guard rows.count == 1, let row = rows.first else { return }
            result = Self.decodeReviewedReferenceNote(row, target: target, generation: expectedGeneration,
                                                      revision: expectedCatalogRevision)
        }
        guard result != nil, preparedReceipt(for: connection) == expectedGeneration,
              try Self.referenceCatalogRevision(connection) == expectedCatalogRevision else { return nil }
        // Still a snapshot, not a lease after return. The caller must also
        // compare its actual current catalog revision before displaying it.
        return result
    }

    /// - Input: one already validated offline editorial note.
    /// - Output: immutable note identity, with an explicitly requested initial head only on insertion.
    /// - What: retry with identical bytes is a no-op; a conflict aborts the batch.
    /// - Dependencies: exact stored edition and body digest, immutable editorial key.
    private static func insertReviewedReferenceNote(_ db: Connection, _ value: VersionedSkillReferenceNoteInput) throws
        -> VersionedSkillReferenceNoteWriteReceipt {
        guard let editionID = try existingReferenceEdition(db, value.target) else {
            throw VersionedSkillReferenceError.editionUnavailable
        }
        guard try verifiedReferenceBodyForExplicitImport(db, editionID: editionID, digest: value.target.bodySHA256) else {
            throw VersionedSkillReferenceError.bodyDigestMismatch
        }
        let target = value.target.resolved(editionID: editionID)
        let collisions = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT note_id FROM main.versioned_skill_reference_note
            WHERE editorial_id=? COLLATE BINARY
               OR (edition_id=? AND body_sha256=? COLLATE BINARY AND note_sha256=? COLLATE BINARY)
            LIMIT 2
            """, [value.editorialID.uuidString, editionID, target.bodySHA256, value.noteSHA256]))
        let disposition: VersionedSkillReferenceNoteWriteReceipt.Disposition
        let id: Int64
        if collisions.isEmpty {
            try db.run("""
                INSERT INTO main.versioned_skill_reference_note(
                    edition_id,body_sha256,editorial_id,editorial_source,reviewer_declared,reviewed_at,note_sha256,note_utf8)
                VALUES (?,?,?,?,?,?,?,?)
                """, referenceNoteBindings(editionID, value))
            guard db.changes == 1, let inserted = try exactReviewedReferenceNoteID(db, editionID, value) else {
                throw VersionedSkillReferenceError.writeFailed
            }
            id = inserted
            disposition = .inserted
        } else {
            guard collisions.count == 1, let existing = try exactReviewedReferenceNoteID(db, editionID, value),
                  collisions[0][0] as? Int64 == existing else { throw VersionedSkillReferenceError.noteConflict }
            id = existing
            disposition = .alreadyPresent
        }
        let oldHead = try currentReferenceHead(db, editionID: editionID, digest: target.bodySHA256)
        var changed = false
        if disposition == .inserted, value.head == .ifAbsent, oldHead == nil {
            try changeReferenceHead(db, editionID: editionID, current: nil, selected: id)
            changed = true
        }
        return .init(target: target, noteID: id, disposition: disposition,
                     selectedAsCurrentReference: changed || oldHead == id, referenceHeadChanged: changed)
    }

    /// - Input: a validated exact guide/version/source/digest and optional ID.
    /// - Output: one matching licensed immutable edition identity only.
    /// - What: metadata verification; no stored Markdown or summary is read.
    /// - Dependencies: binary comparisons and bounded primary/unique keys.
    private static func existingReferenceEdition(_ db: Connection, _ target: VersionedSkillReferenceTarget) throws -> Int64? {
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT edition_id,CAST(license_id AS BLOB),CAST(license_notice AS BLOB)
            FROM main.versioned_skill_edition
            WHERE guide_id=? COLLATE BINARY AND version_label=? COLLATE BINARY
              AND source_origin=? COLLATE BINARY AND source_locator=? COLLATE BINARY AND source_revision=? COLLATE BINARY
              AND body_sha256=? COLLATE BINARY
              AND typeof(license_id)='text' AND typeof(license_notice)='text'
              AND length(CAST(license_id AS BLOB)) BETWEEN 1 AND ?
              AND length(CAST(license_notice AS BLOB)) BETWEEN 1 AND ?
              AND upper(license_id) NOT IN ('UNKNOWN','NOASSERTION','NONE','UNLICENSED','N/A')
              AND EXISTS (
                  SELECT 1 FROM main.versioned_skill_body b
                  WHERE b.body_sha256=versioned_skill_edition.body_sha256 COLLATE BINARY
                    AND typeof(b.byte_count)='integer' AND b.byte_count BETWEEN 1 AND ?
              )
            LIMIT 2
            """, [target.guideID, target.versionLabel, target.sourceOrigin, target.sourceLocator,
                   target.sourceRevision, target.bodySHA256, Int64(VersionedSkillCatalogLimits.identityBytes),
                   Int64(VersionedSkillCatalogLimits.licenseNoticeBytes), Int64(VersionedSkillCatalogLimits.bodyBytes)]))
        let placeholders = ["unknown", "noassertion", "none", "unlicensed", "n/a"]
        guard rows.count == 1, let row = rows.first, row.count == 3,
              let id = row[0] as? Int64, id > 0, target.editionID.map({ $0 == id }) ?? true,
              let license = strictReferenceText(row[1]), VersionedSkillCatalogIdentity.validIdentifier(license),
              !placeholders.contains(license.lowercased()),
              let notice = strictReferenceText(row[2]),
              VersionedSkillCatalogIdentity.validText(notice, maxBytes: VersionedSkillCatalogLimits.licenseNoticeBytes),
              !placeholders.contains(notice.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        else { return nil }
        return id
    }

    /// - Input: exactly identified existing immutable edition body.
    /// - Output: whether bounded bytes hash to the supplied digest.
    /// - What: only explicit offline editorial import verifies the existing
    ///   body bytes. Does not parse, return or execute them.
    /// - Dependencies: exact edition/digest and bounded BLOB.
    private static func verifiedReferenceBodyForExplicitImport(_ db: Connection, editionID: Int64, digest: String) throws -> Bool {
        let statement = try db.prepare("""
            SELECT b.markdown_utf8,b.byte_count
            FROM main.versioned_skill_edition e JOIN main.versioned_skill_body b
              ON e.body_sha256=b.body_sha256 COLLATE BINARY
            WHERE e.edition_id=? AND e.body_sha256=? COLLATE BINARY
              AND typeof(b.markdown_utf8)='blob' AND length(b.markdown_utf8) BETWEEN 1 AND ?
              AND b.byte_count=length(b.markdown_utf8) LIMIT 1
            """, [editionID, digest, Int64(VersionedSkillCatalogLimits.bodyBytes)])
        guard let row = try statement.failableNext(), let blob = row[0] as? Blob,
              let size = row[1] as? Int64, size == Int64(blob.bytes.count) else { return false }
        let bytes = Data(blob.bytes)
        return VersionedSkillCatalogIdentity.validBody(bytes)
            && VersionedSkillCatalogIdentity.digest(bytes).utf8.elementsEqual(digest.utf8)
    }

    /// - Input: Resolved edition ID and validated editorial note input.
    /// - Output: Ordered SQL bindings corresponding to immutable note identity and bytes.
    /// - What: Preserves exact UTF-8 content and editorial facts for insert or idempotence comparison.
    /// - Dependencies: SQLite Binding/Blob and reference note input.
    private static func referenceNoteBindings(_ editionID: Int64, _ value: VersionedSkillReferenceNoteInput) -> [Binding?] {
        [editionID, value.target.bodySHA256, value.editorialID.uuidString, value.editorialSource,
         value.reviewerDeclared, value.reviewedAt.timeIntervalSince1970, value.noteSHA256,
         Blob(bytes: Array(value.text.utf8))]
    }

    /// - Input: SQLite connection, resolved edition ID and validated note input.
    /// - Output: Stored note ID for an exact row, or nil; database failures throw.
    /// - What: Compares every immutable declared field and note bytes, not a partial identifier match.
    /// - Dependencies: Typed SQL scalar and referenceNoteBindings.
    private static func exactReviewedReferenceNoteID(_ db: Connection, _ editionID: Int64,
                                                      _ value: VersionedSkillReferenceNoteInput) throws -> Int64? {
        try db.scalar("""
            SELECT note_id FROM main.versioned_skill_reference_note
            WHERE edition_id=? AND body_sha256=? COLLATE BINARY AND editorial_id=? COLLATE BINARY
              AND editorial_source=? COLLATE BINARY AND reviewer_declared=? COLLATE BINARY
              AND reviewed_at=? AND note_sha256=? COLLATE BINARY AND note_utf8=? LIMIT 1
            """, referenceNoteBindings(editionID, value)) as? Int64
    }

    /// Verify the one explicitly chosen existing note before changing a head.
    /// A corrupt note can be withdrawn, but cannot be newly selected.
    /// - Input: Connection, exact resolved target, note ID, startup generation and catalogue revision.
    /// - Output: True only when the bounded selected note decodes for that exact target.
    /// - What: Checks existing note before a head selection; no imported body retrieval or approval inference.
    /// - Dependencies: Bounded SQLite projection, shared note decoder and generation receipt.
    private static func validReferenceNoteForSelection(_ db: Connection, target: VersionedSkillReferenceTarget,
        noteID: Int64, generation: DatabaseStartupReadReceipt, revision: Int64) throws -> Bool {
        guard let editionID = target.editionID else { return false }
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT note_id,CAST(editorial_id AS BLOB),CAST(editorial_source AS BLOB),
                   CAST(reviewer_declared AS BLOB),reviewed_at,CAST(note_sha256 AS BLOB),note_utf8
            FROM main.versioned_skill_reference_note
            WHERE edition_id=? AND note_id=? AND body_sha256=? COLLATE BINARY
              AND typeof(editorial_id)='text' AND typeof(editorial_source)='text'
              AND typeof(reviewer_declared)='text' AND typeof(note_sha256)='text'
              AND typeof(reviewed_at) IN ('real','integer') AND typeof(note_utf8)='blob'
              AND length(CAST(editorial_id AS BLOB))=36 AND length(CAST(note_sha256 AS BLOB))=64
              AND length(CAST(editorial_source AS BLOB)) BETWEEN 1 AND ?
              AND length(CAST(reviewer_declared AS BLOB)) BETWEEN 1 AND ?
              AND length(note_utf8) BETWEEN 1 AND ? LIMIT 1
            """, [editionID, noteID, target.bodySHA256, Int64(VersionedSkillCatalogLimits.sourceBytes),
                   Int64(VersionedSkillCatalogLimits.identityBytes), Int64(VersionedSkillReferenceLimits.maximumNoteBytes)]))
        guard rows.count == 1, let row = rows.first else { return false }
        return decodeReviewedReferenceNote(row, target: target, generation: generation, revision: revision) != nil
    }

    /// - Input: Connection, edition ID, note ID and body digest.
    /// - Output: True if the exact owning note row exists; database errors throw.
    /// - What: Checks the pointer target identity without interpreting note content.
    /// - Dependencies: SQLite scalar query with binary digest matching.
    private static func exactReferenceNoteOwner(_ db: Connection, editionID: Int64,
                                                noteID: Int64, digest: String) throws -> Bool {
        try db.scalar("""
            SELECT 1 FROM main.versioned_skill_reference_note
            WHERE edition_id=? AND note_id=? AND body_sha256=? COLLATE BINARY LIMIT 1
            """, editionID, noteID, digest) as? Int64 == 1
    }

    /// - Input: Connection, edition ID and its exact body digest.
    /// - Output: Current note ID or nil; ambiguous or inconsistent pointers throw.
    /// - What: Reads and validates the one existing head without changing it.
    /// - Dependencies: Bounded SQLite rows and exactReferenceNoteOwner.
    private static func currentReferenceHead(_ db: Connection, editionID: Int64, digest: String) throws -> Int64? {
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT note_id FROM main.versioned_skill_reference_head WHERE edition_id=? LIMIT 2
            """, editionID))
        if rows.isEmpty { return nil }
        guard rows.count == 1, let id = rows.first?[0] as? Int64, id > 0,
              try exactReferenceNoteOwner(db, editionID: editionID, noteID: id, digest: digest) else {
            throw VersionedSkillReferenceError.headConflict
        }
        return id
    }

    /// - Input: a previously compared exact pointer, including explicit nil.
    /// - Output: one pointer mutation; caller already holds the write transaction.
    /// - What: no silent overwrite, no note or edition body update.
    /// - Dependencies: exact owner and reference head trigger.
    private static func changeReferenceHead(_ db: Connection, editionID: Int64, current: Int64?, selected: Int64?) throws {
        switch (current, selected) {
        case (nil, let next?):
            try db.run("INSERT INTO main.versioned_skill_reference_head(edition_id,note_id) VALUES (?,?)", editionID, next)
        case (let old?, let next?):
            try db.run("UPDATE main.versioned_skill_reference_head SET note_id=? WHERE edition_id=? AND note_id=?",
                       next, editionID, old)
        case (let old?, nil):
            try db.run("DELETE FROM main.versioned_skill_reference_head WHERE edition_id=? AND note_id=?", editionID, old)
        case (nil, nil): return
        }
        guard db.changes == 1 else { throw VersionedSkillReferenceError.headConflict }
    }

    /// - Input: Connection inside the caller's SQLite operation.
    /// - Output: Nonnegative stored catalog revision, or a thrown error.
    /// - What: Reads the existing revision fact rather than generating a revision token.
    /// - Dependencies: SQLite singleton revision row.
    private static func referenceCatalogRevision(_ db: Connection) throws -> Int64 {
        guard let revision = try db.scalar("SELECT revision FROM main.versioned_skill_catalog_revision WHERE id=1") as? Int64,
              revision >= 0 else { throw VersionedSkillReferenceError.writeFailed }
        return revision
    }

    /// - Input: SQL projection of one current selected note, exact scope and generation.
    /// - Output: validated inert note bytes and explicit declared editorial provenance.
    /// - What: corrupted bytes/digest/identity fail closed, no guessed facts or compatibility.
    /// - Dependencies: bounded UTF-8 and shared note validation.
    private static func decodeReviewedReferenceNote(_ row: [Binding?], target: VersionedSkillReferenceTarget,
        generation: DatabaseStartupReadReceipt, revision: Int64) -> VersionedSkillReferenceNoteRead? {
        guard row.count == 7, let noteID = row[0] as? Int64, noteID > 0,
              let editorial = strictReferenceText(row[1]), let editorialID = UUID(uuidString: editorial),
              editorialID.uuidString.utf8.elementsEqual(editorial.utf8),
              let source = strictReferenceText(row[2]), VersionedSkillReferenceValidation.validEditorialSource(source),
              let reviewer = strictReferenceText(row[3]), VersionedSkillReferenceValidation.validReviewer(reviewer),
              let seconds = (row[4] as? Double) ?? (row[4] as? Int64).map(Double.init),
              let digest = strictReferenceText(row[5]), let blob = row[6] as? Blob,
              let text = String(bytes: blob.bytes, encoding: .utf8), text.utf8.elementsEqual(blob.bytes),
              VersionedSkillCatalogIdentity.validTimestamp(Date(timeIntervalSince1970: seconds)),
              VersionedSkillReferenceValidation.validApprovedNoteText(text, expectedSHA256: digest) else { return nil }
        return .init(target: target, noteID: noteID, editorialID: editorialID, editorialSource: source,
                     reviewerDeclared: reviewer, reviewedAt: Date(timeIntervalSince1970: seconds), text: text,
                     noteSHA256: digest, generation: generation, catalogRevision: revision)
    }

    /// - Input: One projected SQLite binding.
    /// - Output: Exact valid UTF-8 decoded text, otherwise nil.
    /// - What: Rejects non-BLOB or invalid UTF-8 without repair or normalization.
    /// - Dependencies: SQLite Blob and Swift UTF-8 decoder.
    private static func strictReferenceText(_ value: Binding?) -> String? {
        guard let blob = value as? Blob, let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { return nil }
        return text
    }
}
