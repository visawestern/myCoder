import Foundation
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Separate approved own editorial reference note seed", .serialized)
struct VersionedManualSkillReferenceSeedTests {
    @Test("Exact bundled notes cover nine own approved editions with separate editorial identity and digest")
    func exactManifest() throws {
        let notes = try VersionedManualSkillReferenceSeed.bundledNotes()
        let editions = try VersionedManualSkillSeed.bundledEditions()
        #expect(notes.count == 9 && editions.count == 9)
        #expect(Set(notes.map(\.editorialID)).count == 9)
        #expect(Set(notes.map { Data($0.target.guideID.utf8) }).count == 8)
        for note in notes {
            let target = note.target
            let matches = editions.filter {
                $0.guideID.utf8.elementsEqual(target.guideID.utf8)
                    && $0.versionLabel.utf8.elementsEqual(target.versionLabel.utf8)
            }
            #expect(matches.count == 1)
            let edition = try #require(matches.first)
            guard case .reviewedBody(_, let digest) = edition.content else {
                Issue.record("Reviewed edition has no body")
                continue
            }
            #expect(target.editionID == nil && target.sourceOrigin == edition.sourceOrigin)
            #expect(target.sourceLocator == edition.sourceLocator && target.sourceRevision == edition.sourceRevision)
            #expect(target.bodySHA256 == digest)
            #expect(note.noteSHA256 == VersionedSkillCatalogIdentity.digest(Data(note.text.utf8)))
            #expect(note.head == .ifAbsent && note.isValid)
            #expect(note.reviewerDeclared == "OpenAI Dot (editorial review)")
            #expect(note.editorialSource.hasSuffix("#editorialID=" + note.editorialID.uuidString))
            #expect(note.reviewedAt == Date(timeIntervalSince1970: 1_798_393_260))
            #expect(!note.text.contains(";") && !note.text.contains("://"))
        }
        #expect(notes.first(where: { $0.target.guideID == "manual-swiftui-macos-line-wrapping" })?.noteSHA256
            == "5d5567d9edb1386f367269c759227bafd93566eb22124b8f5db9afd26710bae0")
    }

    @Test("Invented self-consistent note or modified upstream bytes cannot pass fixed seed approval")
    func rejectsChangedBytes() throws {
        let data = try VersionedManualSkillReferenceSeed.bundledData()
        let source = try VersionedManualSkillSeed.bundledData()
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var notes = try #require(json["notes"] as? [[String: Any]])
        let extra = "Synthetic unapproved replacement."
        notes[0]["text"] = extra
        notes[0]["noteSHA256"] = VersionedSkillCatalogIdentity.digest(Data(extra.utf8))
        json["notes"] = notes
        let changed = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
        #expect(throws: VersionedManualSkillReferenceSeed.SeedError.invalidManifest) {
            _ = try VersionedManualSkillReferenceSeed.decode(changed, sourceSeed: source)
        }
        var alteredSource = source
        alteredSource.append(0x20)
        #expect(throws: VersionedManualSkillReferenceSeed.SeedError.invalidManifest) {
            _ = try VersionedManualSkillReferenceSeed.decode(data, sourceSeed: alteredSource)
        }
    }

    @Test("Explicit import after actual editions preserves selected heads, historical note and replay withdrawal")
    func importAndExactReplay() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db), generation = try #require(db.startupReadReceipt)
        _ = try db.importReviewedSkillEditions(VersionedManualSkillSeed.bundledEditions(), expectedGeneration: generation)
        let initial = try catalogRevision(sql)
        let first = try VersionedManualSkillReferenceSeed.importBundledNotes(database: db,
            expectedGeneration: generation, expectedCatalogRevision: initial)
        #expect(first.notes.count == 9 && first.notes.allSatisfy { $0.disposition == .inserted && $0.referenceHeadChanged })
        #expect(first.catalogRevision == initial + 18)
        #expect(try count(sql, "versioned_skill_reference_note") == 9)
        #expect(try count(sql, "versioned_skill_reference_head") == 9)
        #expect(try count(sql, "versioned_skill_edition") == 9)
        #expect(try count(sql, "versioned_skill_head") == 8)
        #expect(try count(sql, "versioned_skill_verification") == 0)
        let prepared = try #require(first.notes.first { $0.target.guideID == "manual-swiftui-macos-line-wrapping" })
        let selected = try #require(try db.readCurrentReviewedSkillReferenceNote(target: prepared.target,
            expectedGeneration: generation, expectedCatalogRevision: first.catalogRevision))
        #expect(selected.noteSHA256 == "5d5567d9edb1386f367269c759227bafd93566eb22124b8f5db9afd26710bae0")
        let old = try #require(first.notes.first {
            $0.target.guideID == "manual-swift-architecture-planning" && $0.target.versionLabel == "1.0"
        })
        let new = try #require(first.notes.first {
            $0.target.guideID == "manual-swift-architecture-planning" && $0.target.versionLabel == "1.1"
        })
        #expect(try db.readCurrentReviewedSkillReferenceNote(target: old.target,
            expectedGeneration: generation, expectedCatalogRevision: first.catalogRevision) == nil)
        #expect(try db.readCurrentReviewedSkillReferenceNote(target: new.target,
            expectedGeneration: generation, expectedCatalogRevision: first.catalogRevision)?.noteID == new.noteID)
        let baselineWrites = sql.totalChanges
        let duplicate = try VersionedManualSkillReferenceSeed.importBundledNotes(database: db,
            expectedGeneration: generation, expectedCatalogRevision: first.catalogRevision)
        #expect(duplicate.notes.map(\.noteID) == first.notes.map(\.noteID))
        #expect(duplicate.notes.allSatisfy { $0.disposition == .alreadyPresent && !$0.referenceHeadChanged })
        #expect(duplicate.catalogRevision == first.catalogRevision && sql.totalChanges == baselineWrites)
        let withdrawn = try db.setReviewedSkillReferenceHead(target: prepared.target, expectedCurrentNoteID: prepared.noteID,
            selectedNoteID: nil, expectedGeneration: generation, expectedCatalogRevision: duplicate.catalogRevision)
        let afterWithdrawalWrites = sql.totalChanges
        let replay = try VersionedManualSkillReferenceSeed.importBundledNotes(database: db,
            expectedGeneration: generation, expectedCatalogRevision: withdrawn)
        #expect(replay.catalogRevision == withdrawn && sql.totalChanges == afterWithdrawalWrites)
        #expect(replay.notes.first { $0.noteID == prepared.noteID }?.selectedAsCurrentReference == false)
        #expect(try db.readCurrentReviewedSkillReferenceNote(target: prepared.target,
            expectedGeneration: generation, expectedCatalogRevision: withdrawn) == nil)
        #expect(try count(sql, "versioned_skill_reference_head") == 8)
    }

    @Test("Missing editions and stale revisions fail without creating notes or guide rows")
    func missingAndStaleNoWrites() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db), generation = try #require(db.startupReadReceipt)
        let initial = try catalogRevision(sql)
        let writes = sql.totalChanges
        #expect(throws: VersionedSkillReferenceError.editionUnavailable) {
            _ = try VersionedManualSkillReferenceSeed.importBundledNotes(database: db,
                expectedGeneration: generation, expectedCatalogRevision: initial)
        }
        #expect(sql.totalChanges == writes)
        #expect(try count(sql, "versioned_skill_reference_note") == 0)
        #expect(try count(sql, "versioned_skill_edition") == 0)
        _ = try db.importReviewedSkillEditions(VersionedManualSkillSeed.bundledEditions(), expectedGeneration: generation)
        let after = sql.totalChanges
        #expect(throws: VersionedSkillReferenceError.staleCatalogRevision) {
            _ = try VersionedManualSkillReferenceSeed.importBundledNotes(database: db,
                expectedGeneration: generation, expectedCatalogRevision: initial)
        }
        #expect(sql.totalChanges == after)
        #expect(try count(sql, "versioned_skill_reference_note") == 0)
    }

    private func catalogRevision(_ sql: Connection) throws -> Int64 {
        try #require(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64)
    }

    private func count(_ sql: Connection, _ table: String) throws -> Int64 {
        try #require(try sql.scalar("SELECT COUNT(*) FROM " + table) as? Int64)
    }
}
