import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

/// Synthetic isolated catalogue records, never user data or a live skill.
@Suite("Separate editorial skill reference notes", .serialized)
struct VersionedSkillReferenceNoteTests {
    private let time = Date(timeIntervalSince1970: 1_704_067_200.125)
    private let origin = "github:synthetic/fixture"

    @Test("Exact editorial notes persist without body preview; replay and explicit CAS preserve head history")
    func persistenceAndHeadChoices() throws {
        let scratch = try TestDatabaseScratch.directory("skill-reference-notes")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("fixture.sqlite"))
        defer { manager.disconnectForReset() }
        let sql = try #require(manager.db)
        let generation = try #require(manager.startupReadReceipt)
        let first = try seed(sql, id: 1, guide: "fixture", version: "1.0", current: true)
        let next = try seed(sql, id: 2, guide: "fixture", version: "1.1", current: false)
        let initial = try revision(sql)
        let n1 = note(for: first, text: "The two labels have independent layout limits.", head: .ifAbsent)
        let n2 = note(for: first, text: "The reading anchor remains a separate observed UI fact.", head: .ifAbsent)
        let inserted = try manager.importReviewedOwnSkillReferenceNotes([n1], expectedGeneration: generation,
                                                                        expectedCatalogRevision: initial)
        let firstWrite = try #require(inserted.notes.first)
        #expect(firstWrite.disposition == .inserted && firstWrite.referenceHeadChanged)
        #expect(firstWrite.target == first)
        #expect(inserted.catalogRevision == initial + 2)
        let beforeReplay = sql.totalChanges
        let replay = try manager.importReviewedOwnSkillReferenceNotes([n1], expectedGeneration: generation,
                                                                      expectedCatalogRevision: inserted.catalogRevision)
        #expect(replay.notes.first?.noteID == firstWrite.noteID)
        #expect(replay.notes.first?.disposition == .alreadyPresent)
        #expect(replay.notes.first?.referenceHeadChanged == false && replay.catalogRevision == inserted.catalogRevision)
        #expect(sql.totalChanges == beforeReplay)

        let second = try manager.importReviewedOwnSkillReferenceNotes([n2], expectedGeneration: generation,
                                                                     expectedCatalogRevision: replay.catalogRevision)
        let secondWrite = try #require(second.notes.first)
        #expect(secondWrite.noteID != firstWrite.noteID)
        #expect(secondWrite.disposition == .inserted && !secondWrite.referenceHeadChanged)
        #expect(!secondWrite.selectedAsCurrentReference && second.catalogRevision == replay.catalogRevision + 1)
        let changed = try manager.setReviewedSkillReferenceHead(target: first, expectedCurrentNoteID: firstWrite.noteID,
            selectedNoteID: secondWrite.noteID, expectedGeneration: generation, expectedCatalogRevision: second.catalogRevision)
        #expect(changed == second.catalogRevision + 1)
        #expect(throws: VersionedSkillReferenceError.headConflict) {
            try manager.setReviewedSkillReferenceHead(target: first, expectedCurrentNoteID: firstWrite.noteID,
                selectedNoteID: nil, expectedGeneration: generation, expectedCatalogRevision: changed)
        }
        #expect(try revision(sql) == changed)
        let withdrawn = try manager.setReviewedSkillReferenceHead(target: first, expectedCurrentNoteID: secondWrite.noteID,
            selectedNoteID: nil, expectedGeneration: generation, expectedCatalogRevision: changed)
        #expect(withdrawn == changed + 1)
        let afterWithdrawal = try manager.importReviewedOwnSkillReferenceNotes([n1], expectedGeneration: generation,
                                                                               expectedCatalogRevision: withdrawn)
        #expect(afterWithdrawal.notes.first?.disposition == .alreadyPresent)
        #expect(afterWithdrawal.notes.first?.selectedAsCurrentReference == false)
        #expect(afterWithdrawal.catalogRevision == withdrawn)
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: first, expectedGeneration: generation,
                                                                  expectedCatalogRevision: withdrawn) == nil)
        let reselected = try manager.setReviewedSkillReferenceHead(target: first, expectedCurrentNoteID: nil,
            selectedNoteID: firstWrite.noteID, expectedGeneration: generation, expectedCatalogRevision: withdrawn)
        #expect(reselected == withdrawn + 1)
        #expect(try count(sql, "versioned_skill_reference_note") == 2)
        #expect(try count(sql, "versioned_skill_verification") == 0)

        manager.disconnectForReset()
        manager.reopenAfterReset()
        let reopened = try #require(manager.db)
        let newGeneration = try #require(manager.startupReadReceipt)
        #expect(newGeneration != generation)
        #expect(try revision(reopened) == reselected)
        try reopened.execute("PRAGMA query_only=ON")
        let trace = Mutex<[String]>([])
        reopened.trace { query in trace.withLock { $0.append(query) } }
        let writes = reopened.totalChanges
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: first, expectedGeneration: generation,
                                                                  expectedCatalogRevision: reselected) == nil)
        #expect(trace.withLock { $0.isEmpty })
        let read = try #require(try manager.readCurrentReviewedSkillReferenceNote(target: first,
            expectedGeneration: newGeneration, expectedCatalogRevision: reselected))
        #expect(read.noteID == firstWrite.noteID && read.target == first && read.catalogRevision == reselected)
        #expect(read.text.utf8.elementsEqual(n1.text.utf8) && read.noteSHA256 == n1.noteSHA256)
        #expect(read.editorialID == n1.editorialID && read.editorialSource == n1.editorialSource)
        #expect(read.reviewerDeclared == n1.reviewerDeclared && read.reviewedAt == n1.reviewedAt)
        #expect(read.generation == newGeneration && reopened.totalChanges == writes)
        let statements = trace.withLock { $0.joined(separator: "\n").lowercased() }
        #expect(statements.contains("versioned_skill_reference_note"))
        #expect(!statements.contains("markdown_utf8") && !statements.contains("summary"))
        reopened.trace(nil)
        try reopened.execute("PRAGMA query_only=OFF")
        // Retiring the guide edition keeps historical notes but excludes them from current projection.
        try reopened.run("UPDATE versioned_skill_head SET edition_id=? WHERE guide_id=? COLLATE BINARY", 2, first.guideID)
        let retired = try revision(reopened)
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: first, expectedGeneration: newGeneration,
                                                                  expectedCatalogRevision: retired) == nil)
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: next, expectedGeneration: newGeneration,
                                                                  expectedCatalogRevision: retired) == nil)
        #expect(try count(reopened, "versioned_skill_reference_note") == 2)
    }

    @Test("A late exact-edition conflict rolls back all earlier note and head writes")
    func batchRollbackAndByteIdentity() throws {
        let manager = DatabaseManager.createInMemory()
        let sql = try #require(manager.db)
        let generation = try #require(manager.startupReadReceipt)
        let nfc = "guide-Caf\u{e9}", nfd = "guide-Cafe\u{301}"
        #expect(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
        let a = try seed(sql, id: 10, guide: nfc, version: "1.0", current: true)
        let b = try seed(sql, id: 11, guide: nfd, version: "1.0", current: true)
        let initial = try revision(sql)
        let good = note(for: a, text: "A separate editorial note for the first edition.", head: .ifAbsent)
        // The exact ID belongs to the NFC edition, not this NFC-equal NFD edition.
        let alias = b.resolved(editionID: 10)
        let bad = note(for: alias, text: "The different edition must remain distinct.", head: .ifAbsent)
        #expect(throws: VersionedSkillReferenceError.editionUnavailable) {
            try manager.importReviewedOwnSkillReferenceNotes([good, bad], expectedGeneration: generation,
                                                             expectedCatalogRevision: initial)
        }
        #expect(try count(sql, "versioned_skill_reference_note") == 0)
        #expect(try count(sql, "versioned_skill_reference_head") == 0)
        #expect(try revision(sql) == initial)
        let applied = try manager.importReviewedOwnSkillReferenceNotes([good], expectedGeneration: generation,
                                                                       expectedCatalogRevision: initial)
        let conflictingEditorial = note(for: a, text: "This would replace the earlier immutable review.",
                                        editorialID: good.editorialID)
        let duplicateDigest = note(for: a, text: good.text)
        for conflict in [conflictingEditorial, duplicateDigest] {
            #expect(throws: VersionedSkillReferenceError.noteConflict) {
                try manager.importReviewedOwnSkillReferenceNotes([conflict], expectedGeneration: generation,
                                                                 expectedCatalogRevision: applied.catalogRevision)
            }
        }
        #expect(try count(sql, "versioned_skill_reference_note") == 1)
        #expect(try revision(sql) == applied.catalogRevision)
        let noteID = try #require(applied.notes.first?.noteID)
        #expect(throws: VersionedSkillReferenceError.headConflict) {
            try manager.setReviewedSkillReferenceHead(target: b, expectedCurrentNoteID: nil,
                selectedNoteID: noteID, expectedGeneration: generation, expectedCatalogRevision: applied.catalogRevision)
        }
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: b, expectedGeneration: generation,
                                                                  expectedCatalogRevision: applied.catalogRevision) == nil)
    }

    @Test("Stale catalog revision refuses a read before any note SQL even within one prepared generation")
    func staleRevision() throws {
        let manager = DatabaseManager.createInMemory()
        let sql = try #require(manager.db), generation = try #require(manager.startupReadReceipt)
        let target = try seed(sql, id: 20, guide: "fixture-revision", version: "1.0", current: true)
        let oldRevision = try revision(sql)
        let input = note(for: target, text: "The source metadata and recorded edition remain distinct.", head: .ifAbsent)
        let applied = try manager.importReviewedOwnSkillReferenceNotes([input], expectedGeneration: generation,
                                                                       expectedCatalogRevision: oldRevision)
        try sql.execute("PRAGMA query_only=ON")
        let trace = Mutex<[String]>([])
        sql.trace { value in trace.withLock { $0.append(value) } }
        defer { sql.trace(nil) }
        let writes = sql.totalChanges
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: target, expectedGeneration: generation,
                                                                  expectedCatalogRevision: oldRevision) == nil)
        let stale = trace.withLock { $0.joined(separator: "\n").lowercased() }
        #expect(stale.contains("versioned_skill_catalog_revision") && !stale.contains("versioned_skill_reference_note"))
        #expect(!stale.contains("note_utf8") && !stale.contains("markdown_utf8"))
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: target, expectedGeneration: generation,
                                                                  expectedCatalogRevision: applied.catalogRevision) != nil)
        #expect(sql.totalChanges == writes)
    }

    @Test("Exact byte limits, unknown digest, unsupported note text and corrupt edition bytes fail closed")
    func byteBoundsAndBodyDigest() throws {
        let manager = DatabaseManager.createInMemory()
        let sql = try #require(manager.db), generation = try #require(manager.startupReadReceipt)
        let good = try seed(sql, id: 30, guide: "fixture-bounds", version: "1.0", current: true)
        let corrupt = try seed(sql, id: 31, guide: "fixture-corrupt", version: "1.0", current: true, wrongBodyDigest: true)
        let noLicense = try seed(sql, id: 32, guide: "fixture-license", version: "1.0", current: true,
                                 licenseID: "UNLICENSED")
        let noNotice = try seed(sql, id: 33, guide: "fixture-notice", version: "1.0", current: true,
                                licenseNotice: "noassertion")
        let initial = try revision(sql)
        let boundary = String(repeating: "я", count: 1_024)
        #expect(boundary.utf8.count == VersionedSkillReferenceLimits.maximumNoteBytes)
        let malformedSource = VersionedSkillReferenceTarget(editionID: good.editionID, guideID: good.guideID,
            versionLabel: good.versionLabel, sourceOrigin: "https:fixture", sourceLocator: good.sourceLocator,
            sourceRevision: good.sourceRevision, bodySHA256: good.bodySHA256)
        let invalid = [
            note(for: malformedSource, text: "An invalid source namespace."),
            note(for: good, text: boundary + "!"),
            note(for: good, text: "A harmless plain note.", noteDigest: String(repeating: "0", count: 64)),
            note(for: good, text: "Run a synthetic example command."),
            note(for: good, text: "Two\nlines"),
            note(for: good, text: "A harmless note.", reviewer: " reviewer ")
        ]
        for candidate in invalid {
            #expect(throws: VersionedSkillReferenceError.invalidNote(index: 0)) {
                try manager.importReviewedOwnSkillReferenceNotes([candidate], expectedGeneration: generation,
                                                                 expectedCatalogRevision: initial)
            }
        }
        #expect(throws: VersionedSkillReferenceError.bodyDigestMismatch) {
            try manager.importReviewedOwnSkillReferenceNotes([note(for: corrupt, text: "An unrelated reviewed note.")],
                expectedGeneration: generation, expectedCatalogRevision: initial)
        }
        for unavailable in [noLicense, noNotice] {
            #expect(throws: VersionedSkillReferenceError.editionUnavailable) {
                try manager.importReviewedOwnSkillReferenceNotes([note(for: unavailable, text: "A separate synthetic note.")],
                    expectedGeneration: generation, expectedCatalogRevision: initial)
            }
        }
        #expect(try count(sql, "versioned_skill_reference_note") == 0)
        #expect(try revision(sql) == initial)
        let write = try manager.importReviewedOwnSkillReferenceNotes([note(for: good, text: boundary, head: .ifAbsent)],
            expectedGeneration: generation, expectedCatalogRevision: initial)
        let read = try #require(try manager.readCurrentReviewedSkillReferenceNote(target: good,
            expectedGeneration: generation, expectedCatalogRevision: write.catalogRevision))
        #expect(read.text.utf8.elementsEqual(boundary.utf8))
    }

    @Test("Malformed direct note data cannot be selected or returned as editorial evidence")
    func corruptNoteRefusal() throws {
        let manager = DatabaseManager.createInMemory()
        let sql = try #require(manager.db), generation = try #require(manager.startupReadReceipt)
        let target = try seed(sql, id: 40, guide: "fixture-corrupt-note", version: "1.0", current: true)
        let text = "A valid-shaped synthetic note with a mismatched digest."
        // Synthetic damaged record, inserted directly to avoid the validating writer.
        try sql.run("""
            INSERT INTO versioned_skill_reference_note(
              note_id,edition_id,body_sha256,editorial_id,editorial_source,reviewer_declared,reviewed_at,note_sha256,note_utf8)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, [Int64(80), Int64(40), target.bodySHA256, UUID().uuidString,
                   "myCoder synthetic fixture", "Synthetic reviewer", time.timeIntervalSince1970,
                   String(repeating: "0", count: 64), Blob(bytes: Array(text.utf8))])
        let before = try revision(sql)
        #expect(throws: VersionedSkillReferenceError.headConflict) {
            try manager.setReviewedSkillReferenceHead(target: target, expectedCurrentNoteID: nil,
                selectedNoteID: 80, expectedGeneration: generation, expectedCatalogRevision: before)
        }
        #expect(try revision(sql) == before)
        try sql.run("INSERT INTO versioned_skill_reference_head(edition_id,note_id) VALUES (?,?)", Int64(40), Int64(80))
        let direct = try revision(sql)
        #expect(try manager.readCurrentReviewedSkillReferenceNote(target: target, expectedGeneration: generation,
                                                                  expectedCatalogRevision: direct) == nil)
        let cleared = try manager.setReviewedSkillReferenceHead(target: target, expectedCurrentNoteID: 80,
            selectedNoteID: nil, expectedGeneration: generation, expectedCatalogRevision: direct)
        #expect(cleared == direct + 1)
        #expect(try count(sql, "versioned_skill_reference_note") == 1)
    }

    private func seed(_ db: Connection, id: Int64, guide: String, version: String, current: Bool,
                      wrongBodyDigest: Bool = false, licenseID: String = "TEST",
                      licenseNotice: String = "Synthetic test permission") throws -> VersionedSkillReferenceTarget {
        let body = Data("Synthetic raw Markdown edition \(id).".utf8)
        let digest = wrongBodyDigest ? VersionedSkillCatalogIdentity.digest(Data("Different synthetic data".utf8))
                                     : VersionedSkillCatalogIdentity.digest(body)
        if try db.scalar("SELECT 1 FROM versioned_skill_guide WHERE guide_id=? COLLATE BINARY", guide) == nil {
            try db.run("INSERT INTO versioned_skill_guide(guide_id,created_at) VALUES (?,?)", guide, time.timeIntervalSince1970)
        }
        try db.run("INSERT INTO versioned_skill_body(body_sha256,markdown_utf8,byte_count) VALUES (?,?,?)",
                   [digest, Blob(bytes: Array(body)), Int64(body.count)])
        let locator = "Resources/fixture-\(id).md", revision = "fixture-source-\(id)"
        try db.run("""
            INSERT INTO versioned_skill_edition(edition_id,guide_id,version_label,source_origin,source_locator,source_revision,
              license_id,license_notice,author_declared,name,summary,category,tags,stack,declared_requirements,body_sha256,imported_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [id, guide, version, origin, locator, revision, licenseID, licenseNotice,
                   "Synthetic author", "Fixture", "Imported summary is not a separate editorial note", "fixture",
                   "[]", nil, nil, digest, time.timeIntervalSince1970])
        if current { try db.run("INSERT INTO versioned_skill_head(guide_id,edition_id) VALUES (?,?)", guide, id) }
        return .init(editionID: id, guideID: guide, versionLabel: version, sourceOrigin: origin,
                     sourceLocator: locator, sourceRevision: revision, bodySHA256: digest)
    }

    private func note(for target: VersionedSkillReferenceTarget, text: String, editorialID: UUID = UUID(),
                      noteDigest: String? = nil, reviewer: String = "Synthetic reviewer",
                      head: VersionedSkillReferenceNoteInput.Head = .keep) -> VersionedSkillReferenceNoteInput {
        .init(target: target, editorialID: editorialID, editorialSource: "myCoder synthetic editorial fixture",
              reviewerDeclared: reviewer, reviewedAt: time, text: text,
              noteSHA256: noteDigest ?? VersionedSkillCatalogIdentity.digest(Data(text.utf8)), head: head)
    }

    private func revision(_ db: Connection) throws -> Int64 {
        try #require(try db.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64)
    }

    private func count(_ db: Connection, _ table: String) throws -> Int64 {
        try #require(try db.scalar("SELECT COUNT(*) FROM \(table)") as? Int64)
    }
}
