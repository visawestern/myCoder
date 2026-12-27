import Foundation
import Testing
import SQLite
@testable import MyCoderStorage

@Suite("Complete approved reference inventory and isolated import/replay", .serialized)
struct VersionedReviewedReferencePackInventoryTests {
    @Test("All initial approved packs plus seed persist exactly 1639 guides and 1640 editions in isolation")
    func actualCompleteInitialPackSet() throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let initialIDs = [
            "reviewed-reference-pack-001", "reviewed-reference-pack-002", "reviewed-reference-pack-003",
            "reviewed-reference-pack-004", "reviewed-reference-pack-005", "reviewed-reference-pack-006",
            "reviewed-reference-pack-007", "reviewed-reference-pack-008", "reviewed-reference-pack-009",
            "reviewed-reference-pack-010", "reviewed-reference-pack-011", "reviewed-reference-pack-012",
            "reviewed-reference-pack-013", "reviewed-reference-pack-014", "reviewed-reference-pack-015",
            "reviewed-reference-pack-016", "reviewed-reference-pack-017", "reviewed-reference-pack-018",
            "reviewed-reference-pack-019", "reviewed-reference-pack-020", "reviewed-reference-pack-021",
            "reviewed-reference-pack-022", "reviewed-reference-pack-023", "reviewed-reference-pack-024",
            "reviewed-reference-pack-025", "reviewed-reference-pack-026", "reviewed-reference-pack-027",
            "reviewed-reference-pack-028", "reviewed-reference-pack-029", "reviewed-reference-pack-030",
            "reviewed-reference-pack-031", "reviewed-reference-pack-032", "reviewed-reference-pack-033",
            "reviewed-reference-pack-034", "reviewed-reference-pack-035", "reviewed-reference-pack-036",
            "reviewed-reference-pack-037", "reviewed-reference-pack-038", "reviewed-reference-pack-039",
            "reviewed-reference-pack-040", "reviewed-reference-pack-041", "reviewed-reference-pack-042",
            "reviewed-reference-pack-043", "reviewed-reference-pack-044", "reviewed-reference-pack-045",
            "reviewed-reference-pack-046", "reviewed-reference-pack-047", "reviewed-reference-pack-048",
            "reviewed-reference-pack-049", "reviewed-reference-pack-050", "reviewed-reference-pack-051"
        ]
        let initial = inventory.descriptors.filter { initialIDs.contains($0.id) }
        #expect(initial.map(\.id) == initialIDs)
        #expect(initial.map(\.editionCount) == [7, 32, 45, 17, 14, 6, 10, 11, 37, 7, 38, 8, 31, 24, 43, 45, 38, 47, 40, 5, 32, 46, 38, 40, 22, 18, 37, 28, 40, 46, 30, 34, 39, 45, 40, 34, 35, 28, 46, 45, 35, 38, 40, 35, 42, 35, 35, 38, 36, 35, 34])
        #expect(inventory.editionCount >= 1640 && inventory.logicalGuideCount >= 1639)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let seed = try VersionedManualSkillSeed.bundledEditions()
        let seedReceipts = try db.importReviewedSkillEditions(seed, expectedGeneration: generation)
        #expect(seedReceipts.count == 9 && seedReceipts.filter(\.headChanged).count == 8)
        for descriptor in initial {
            let proposals = try VersionedReviewedReferencePack.bundledEditions(packID: descriptor.id)
            let receipts = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
            #expect(receipts.count == descriptor.editionCount)
            #expect(receipts.allSatisfy { $0.disposition == .inserted && $0.headChanged && $0.selectedAsCurrent })
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 1639)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NOT NULL") as? Int64 == 1640)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 1640)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 1639)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        let revision = try #require(sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64)
        for descriptor in initial {
            let proposals = try VersionedReviewedReferencePack.bundledEditions(packID: descriptor.id)
            let receipts = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
            #expect(receipts.count == descriptor.editionCount)
            #expect(receipts.allSatisfy { $0.disposition == .alreadyPresent && !$0.headChanged })
        }
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64 == revision)
    }

}
