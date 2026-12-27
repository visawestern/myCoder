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
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == 0)
        let provisioner = VersionedManualSkillSeedProvisioner()
        async let first = provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        async let second = provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        let (a, b) = try await (first, second)
        let receipts = [a, b]
        #expect(receipts.map(\.insertedCount).sorted() == [0, inventory.editionCount])
        #expect(receipts.map(\.alreadyPresentCount).sorted() == [0, inventory.editionCount])
        #expect(receipts.map(\.headChangedCount).sorted() == [0, inventory.logicalGuideCount])
        #expect(receipts.filter(\.reusedOperation).count == 1)
        #expect(receipts.allSatisfy { $0.isComplete && $0.editionCount == inventory.editionCount
            && $0.guideCount == inventory.logicalGuideCount && $0.completedBatchCount == inventory.descriptors.count + 1 })
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == Int64(inventory.logicalGuideCount))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == Int64(inventory.editionCount))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == Int64(inventory.logicalGuideCount))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64
                == Int64(inventory.editionCount + inventory.logicalGuideCount))
    }

    @Test("Cleared original and approved-pack heads stay cleared on repeat and physical DB reopen")
    func duplicateSeedDoesNotRecreateClearedSelection() async throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let packID = try #require(inventory.descriptors.first?.id)
        let packGuide = try #require(try VersionedReviewedReferencePack.bundledEditions(packID: packID).first?.guideID)
        let scratch = try TestDatabaseScratch.directory("manual-skill-multipack-provisioning")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("catalog.sqlite"))
        defer { manager.disconnectForReset() }
        let generation = try #require(manager.startupReadReceipt)
        let firstProvisioner = VersionedManualSkillSeedProvisioner()
        let revisionAfterClear: Int64
        do {
            let first = try await firstProvisioner.initializeReviewedLibrary(database: manager, expectedGeneration: generation)
            #expect(first.isComplete && first.insertedCount == inventory.editionCount)
            #expect(first.headChangedCount == inventory.logicalGuideCount)
            let sql = try #require(manager.db)
            // Standalone scratch DB only: model two explicit head deselections.
            try sql.run("DELETE FROM versioned_skill_head WHERE guide_id=?", "manual-swift-architecture-planning")
            try sql.run("DELETE FROM versioned_skill_head WHERE guide_id=?", packGuide)
            revisionAfterClear = try #require(sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64)
            let total = sql.totalChanges
            let duplicate = try await firstProvisioner.initializeReviewedLibrary(database: manager, expectedGeneration: generation)
            #expect(duplicate.isComplete && duplicate.insertedCount == 0 && duplicate.alreadyPresentCount == inventory.editionCount)
            #expect(duplicate.headChangedCount == 0 && duplicate.reusedOperation && sql.totalChanges == total)
            #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == Int64(inventory.logicalGuideCount - 2))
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
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64 == revisionAfterClear)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == Int64(inventory.logicalGuideCount - 2))
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE guide_id='manual-swift-architecture-planning'")
                as? Int64 == 2)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head WHERE guide_id=?", packGuide) as? Int64 == 0)
    }

    @Test("A pack conflict rolls back that batch, preserves prior committed seed and permits honest explicit retry")
    func partialFailureDoesNotOverwriteOrCacheComplete() async throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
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
        #expect(!first.isComplete && first.failedBatchID == firstPack.id && first.failure == .conflict)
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
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64 == revision)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == Int64(manual.count + 1))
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
    }
}
