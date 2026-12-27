import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Explicit local manual skill library provisioning", .serialized)
struct VersionedManualSkillProvisioningTests {
    @Test("Two concurrent authorized openings share one atomic local seed operation")
    func coalescesConcurrentOpenings() async throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == 0)
        let provisioner = VersionedManualSkillSeedProvisioner()
        async let first = provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        async let second = provisioner.initializeReviewedLibrary(database: db, expectedGeneration: generation)
        let (a, b) = try await (first, second)
        let receipts = [a, b]
        #expect(receipts.map(\.insertedCount).sorted() == [0, 9])
        #expect(receipts.map(\.alreadyPresentCount).sorted() == [0, 9])
        #expect(receipts.map(\.headChangedCount).sorted() == [0, 8])
        #expect(receipts.filter(\.reusedOperation).count == 1)
        #expect(receipts.allSatisfy { $0.editionCount == 9 && $0.guideCount == 8 })
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 8)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64 == 9)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 8)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64 == 17)
    }

    @Test("A cleared head stays cleared after repeated opening and physical DB reopen")
    func duplicateSeedDoesNotRecreateClearedSelection() async throws {
        let scratch = try TestDatabaseScratch.directory("manual-skill-provisioning")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("catalog.sqlite"))
        defer { manager.disconnectForReset() }
        let generation = try #require(manager.startupReadReceipt)
        let firstProvisioner = VersionedManualSkillSeedProvisioner()
        let revisionAfterClear: Int64
        do {
            let first = try await firstProvisioner.initializeReviewedLibrary(database: manager, expectedGeneration: generation)
            #expect(first.insertedCount == 9 && first.headChangedCount == 8)
            let sql = try #require(manager.db)
            // Standalone scratch DB only: model explicit head deselection.
            try sql.run("DELETE FROM versioned_skill_head WHERE guide_id=?", "manual-swift-architecture-planning")
            revisionAfterClear = try #require(sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64)
            let total = sql.totalChanges
            let duplicate = try await firstProvisioner.initializeReviewedLibrary(database: manager,
                                                                                  expectedGeneration: generation)
            #expect(duplicate.insertedCount == 0 && duplicate.alreadyPresentCount == 9 && duplicate.headChangedCount == 0)
            #expect(duplicate.reusedOperation && sql.totalChanges == total)
            #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 7)
        }
        manager.disconnectForReset()
        manager.reopenAfterReset()
        let reopened = try #require(manager.startupReadReceipt)
        #expect(reopened != generation)
        let sql = try #require(manager.db)
        let total = sql.totalChanges
        // Fresh coordinator simulates the next application launch.
        let newProvisioner = VersionedManualSkillSeedProvisioner()
        let duplicate = try await newProvisioner.initializeReviewedLibrary(database: manager, expectedGeneration: reopened)
        #expect(duplicate.insertedCount == 0 && duplicate.alreadyPresentCount == 9 && duplicate.headChangedCount == 0)
        #expect(!duplicate.reusedOperation && sql.totalChanges == total)
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision") as? Int64 == revisionAfterClear)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 7)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE guide_id='manual-swift-architecture-planning'")
                as? Int64 == 2)
    }

    @Test("A stale prepared generation cannot provision another database connection")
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
