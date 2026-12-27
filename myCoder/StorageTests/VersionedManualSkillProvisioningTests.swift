import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Explicit multi-pack local skill library provisioning", .serialized)
struct VersionedManualSkillProvisioningTests {
    @Test("Two concurrent authorized openings share one complete local reviewed inventory")
    func coalescesConcurrentOpenings() async throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let expectedNotes = try VersionedManualSkillReferenceSeed.bundledNotes().count
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_note") as? Int64 == 0)
        let provisioner = VersionedManualSkillSeedProvisioner()
        async let first = provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        async let second = provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        let (a, b) = try await (first, second)
        let receipts = [a, b]
        #expect(receipts.map(\.insertedCount).sorted() == [0, inventory.editionCount])
        #expect(receipts.map(\.alreadyPresentCount).sorted() == [0, inventory.editionCount])
        #expect(receipts.map(\.headChangedCount).sorted() == [0, inventory.logicalGuideCount])
        #expect(receipts.map(\.noteInsertedCount).sorted() == [0, expectedNotes])
        #expect(receipts.map(\.noteAlreadyPresentCount).sorted() == [0, expectedNotes])
        #expect(receipts.map(\.noteHeadChangedCount).sorted() == [0, expectedNotes])
        #expect(receipts.allSatisfy { $0.expectedNoteCount == expectedNotes && $0.noteCount == expectedNotes
            && $0.noteFailure == nil && $0.isGuidesComplete })
        #expect(receipts.filter(\.reusedOperation).count == 1)
        #expect(receipts.allSatisfy { $0.isComplete && $0.editionCount == inventory.editionCount
            && $0.guideCount == inventory.logicalGuideCount && $0.completedBatchCount == inventory.descriptors.count + 1 })
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == Int64(inventory.logicalGuideCount))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == Int64(inventory.editionCount))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == Int64(inventory.logicalGuideCount))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_note") as? Int64 == Int64(expectedNotes))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_head") as? Int64 == Int64(expectedNotes))
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64
                == Int64(inventory.editionCount + inventory.logicalGuideCount + 2 * expectedNotes))
    }

    @Test("Cleared guide and withdrawn own note heads stay cleared on repeat and physical DB reopen")
    func duplicateSeedDoesNotRecreateClearedSelection() async throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let approvedNotes = try VersionedManualSkillReferenceSeed.bundledNotes()
        let note = try #require(approvedNotes.first { $0.target.guideID == "manual-swiftui-macos-line-wrapping" })
        let packID = try #require(inventory.descriptors.first?.id)
        let packGuide = try #require(try VersionedReviewedReferencePack.bundledEditions(packID: packID).first?.guideID)
        let scratch = try TestDatabaseScratch.directory("manual-skill-multipack-provisioning")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("catalog.sqlite"))
        defer { manager.disconnectForReset() }
        let generation = try #require(manager.startupReadReceipt)
        let firstProvisioner = VersionedManualSkillSeedProvisioner()
        let revisionAfterClear: Int64
        let withdrawnEditionID: Int64
        do {
            let first = try await firstProvisioner.initializeReviewedLibrary(database: manager, expectedGeneration: generation)
            #expect(first.isComplete && first.insertedCount == inventory.editionCount)
            #expect(first.headChangedCount == inventory.logicalGuideCount)
            #expect(first.noteCount == approvedNotes.count && first.noteInsertedCount == approvedNotes.count)
            #expect(first.noteHeadChangedCount == approvedNotes.count)
            let sql = try #require(manager.db)
            // Standalone scratch DB only: model two explicit head deselections.
            try sql.run("DELETE FROM versioned_skill_head WHERE guide_id=?", "manual-swift-architecture-planning")
            try sql.run("DELETE FROM versioned_skill_head WHERE guide_id=?", packGuide)
            let editionID = try #require(try sql.scalar("SELECT edition_id FROM versioned_skill_edition WHERE guide_id=? AND version_label=?",
                note.target.guideID, note.target.versionLabel) as? Int64)
            withdrawnEditionID = editionID
            let target = note.target.resolved(editionID: editionID)
            let beforeWithdrawal = try #require(try manager.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation))
            let selected = try #require(try manager.readCurrentReviewedSkillReferenceNote(target: target,
                expectedGeneration: generation, expectedCatalogRevision: beforeWithdrawal))
            #expect(selected.noteSHA256 == note.noteSHA256)
            revisionAfterClear = try manager.setReviewedSkillReferenceHead(target: target,
                expectedCurrentNoteID: selected.noteID, selectedNoteID: nil,
                expectedGeneration: generation, expectedCatalogRevision: beforeWithdrawal)
            let total = sql.totalChanges
            let duplicate = try await firstProvisioner.initializeReviewedLibrary(database: manager, expectedGeneration: generation)
            #expect(duplicate.isComplete && duplicate.insertedCount == 0 && duplicate.alreadyPresentCount == inventory.editionCount)
            #expect(duplicate.headChangedCount == 0 && duplicate.reusedOperation && sql.totalChanges == total)
            #expect(duplicate.noteCount == approvedNotes.count && duplicate.noteInsertedCount == 0
                && duplicate.noteAlreadyPresentCount == approvedNotes.count && duplicate.noteHeadChangedCount == 0)
            #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == Int64(inventory.logicalGuideCount - 2))
            #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_head") as? Int64 == Int64(approvedNotes.count - 1))
        }
        manager.disconnectForReset()
        manager.reopenAfterReset()
        let reopened = try #require(manager.startupReadReceipt)
        #expect(reopened != generation)
        let sql = try #require(manager.db)
        let total = sql.totalChanges
        // A fresh coordinator simulates the next application launch.
        let newProvisioner = VersionedManualSkillSeedProvisioner()
        let duplicate = try await newProvisioner.initializeReviewedLibrary(database: manager, expectedGeneration: reopened)
        #expect(duplicate.isComplete && duplicate.insertedCount == 0 && duplicate.alreadyPresentCount == inventory.editionCount)
        #expect(duplicate.headChangedCount == 0 && !duplicate.reusedOperation && sql.totalChanges == total)
        #expect(duplicate.noteCount == approvedNotes.count && duplicate.noteInsertedCount == 0
            && duplicate.noteAlreadyPresentCount == approvedNotes.count && duplicate.noteHeadChangedCount == 0)
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64 == revisionAfterClear)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_note") as? Int64 == Int64(approvedNotes.count))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_head WHERE edition_id=?", withdrawnEditionID) as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_head") as? Int64 == Int64(approvedNotes.count - 1))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == Int64(inventory.logicalGuideCount - 2))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE guide_id='manual-swift-architecture-planning'")
                as? Int64 == 2)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head WHERE guide_id=?", packGuide) as? Int64 == 0)
    }

    @Test("A pack conflict rolls back that batch, preserves prior committed seed and permits honest explicit retry")
    func partialFailureDoesNotOverwriteOrCacheComplete() async throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let expectedNotes = try VersionedManualSkillReferenceSeed.bundledNotes().count
        let firstPack = try #require(inventory.descriptors.first)
        let pack = try VersionedReviewedReferencePack.bundledEditions(packID: firstPack.id)
        // Last edition collides: earlier entries in the *same* pack must roll back.
        let target = try #require(pack.last)
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let conflicting = VersionedSkillImportEdition(guideID: target.guideID, versionLabel: target.versionLabel,
            sourceOrigin: target.sourceOrigin, sourceLocator: target.sourceLocator, sourceRevision: target.sourceRevision,
            licenseID: target.licenseID, licenseNotice: target.licenseNotice, authorDeclared: target.authorDeclared,
            name: target.name, summary: "Pre-existing synthetic conflicting summary", category: target.category,
            tags: target.tags, stack: target.stack, declaredRequirements: target.declaredRequirements, content: target.content)
        let existing = try #require(try db.importReviewedSkillEditions([conflicting], expectedGeneration: generation).first)
        let manual = try VersionedManualSkillSeed.bundledEditions()
        let guideCount = Set(manual.map(\.guideID)).count
        let provisioner = VersionedManualSkillSeedProvisioner()
        let first = try await provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        #expect(!first.isComplete && !first.isGuidesComplete && first.failedBatchID == firstPack.id && first.failure == .conflict)
        #expect(first.expectedNoteCount == expectedNotes)
        #expect(first.noteCount == 0 && first.noteFailure == nil && first.noteInsertedCount == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_note") as? Int64 == 0)
        #expect(first.completedBatchCount == 1 && first.expectedBatchCount == inventory.descriptors.count + 1)
        #expect(first.expectedEditionCount == inventory.editionCount && first.expectedGuideCount == inventory.logicalGuideCount)
        #expect(first.editionCount == manual.count && first.guideCount == guideCount)
        #expect(first.insertedCount == manual.count && first.alreadyPresentCount == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == Int64(manual.count + 1))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == Int64(guideCount))
        #expect(try sql.scalar("SELECT summary FROM versioned_skill_edition WHERE edition_id=?", existing.editionID)
                as? String == conflicting.summary)
        let revision = try #require(sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64)
        let repeated = try await provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        #expect(!repeated.isComplete && !repeated.reusedOperation && repeated.failedBatchID == firstPack.id)
        #expect(repeated.editionCount == manual.count && repeated.guideCount == guideCount)
        #expect(repeated.insertedCount == 0 && repeated.alreadyPresentCount == manual.count)
        #expect(repeated.noteCount == 0 && repeated.noteFailure == nil)
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64 == revision)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == Int64(manual.count + 1))
    }

    @Test("Separate own note conflict rolls back all note writes without relabeling completed guides")
    func noteFailureRetainsGuideCountsAndRetries() async throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let notes = try VersionedManualSkillReferenceSeed.bundledNotes()
        let manual = try VersionedManualSkillSeed.bundledEditions()
        let target = try #require(notes.last)
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        _ = try db.importReviewedSkillEditions(manual, expectedGeneration: generation)
        let revision = try #require(try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation))
        let text = "Synthetic conflicting own editorial note."
        let conflicting = VersionedSkillReferenceNoteInput(target: target.target,
            editorialID: target.editorialID, editorialSource: target.editorialSource,
            reviewerDeclared: target.reviewerDeclared, reviewedAt: target.reviewedAt,
            text: text, noteSHA256: VersionedSkillCatalogIdentity.digest(Data(text.utf8)))
        let existing = try db.importReviewedOwnSkillReferenceNotes([conflicting],
            expectedGeneration: generation, expectedCatalogRevision: revision)
        let existingNote = try #require(existing.notes.first)
        // Last pinned note conflicts: prior attempted note insertions must roll back atomically.
        let provisioner = VersionedManualSkillSeedProvisioner()
        let first = try await provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        #expect(first.isGuidesComplete && !first.isComplete && first.failedBatchID == nil && first.failure == nil)
        #expect(first.guideCount == inventory.logicalGuideCount && first.editionCount == inventory.editionCount)
        #expect(first.expectedNoteCount == notes.count && first.noteCount == 0 && first.noteFailure == .conflict)
        #expect(first.noteInsertedCount == 0 && first.noteAlreadyPresentCount == 0 && first.noteHeadChangedCount == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_note") as? Int64 == 1)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_head") as? Int64 == 0)
        #expect(try sql.scalar("SELECT CAST(note_utf8 AS TEXT) FROM versioned_skill_reference_note WHERE note_id=?",
            existingNote.noteID) as? String == text)
        let after = try #require(try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation))
        let retry = try await provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        #expect(!retry.reusedOperation && retry.isGuidesComplete && !retry.isComplete && retry.noteFailure == .conflict)
        #expect(retry.editionCount == inventory.editionCount && retry.insertedCount == 0 && retry.noteCount == 0)
        #expect(try db.readCurrentVersionedSkillCatalogRevision(expectedGeneration: generation) == after)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_note") as? Int64 == 1)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
    }

    @Test("Old prepared generation cannot provision a reopened connection")
    func staleGenerationRefusedBeforeImport() async throws {
        let manager = DatabaseManager.createInMemory()
        let generation = try #require(manager.startupReadReceipt)
        manager.disconnectForReset()
        manager.reopenAfterReset()
        let fresh = try #require(manager.startupReadReceipt)
        let sql = try #require(manager.db)
        #expect(generation != fresh)
        let provisioner = VersionedManualSkillSeedProvisioner()
        do {
            _ = try await provisioner.initializeReviewedLibrary(database: manager, expectedGeneration: generation)
            Issue.record("Stale generation unexpectedly provisioned")
        } catch let error as VersionedSkillImportError {
            #expect(error == .staleGeneration)
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_reference_note") as? Int64 == 0)
    }
}
