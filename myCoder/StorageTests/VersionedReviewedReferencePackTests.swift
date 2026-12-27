import Foundation
import Testing
import SQLite
@testable import MyCoderStorage

@Suite("Pinned independently reviewed local reference packs", .serialized)
struct VersionedReviewedReferencePackTests {
    private let packID = "reviewed-reference-pack-001"

    @Test("Actual approved seven guides preserve body, source, editor and rights facts")
    func actualApprovedPack() throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let approved = inventory.descriptors
        #expect(inventory.editionCount == 9 + approved.reduce(0) { $0 + $1.editionCount })
        #expect(inventory.logicalGuideCount >= 15 && inventory.logicalGuideCount <= inventory.editionCount)
        let descriptor = try #require(approved.first(where: { $0.id == packID }))
        #expect(descriptor.editionCount == 7)
        #expect(descriptor.logicalGuideCount == 7)
        let bytes = try VersionedReviewedReferencePack.bundledData(packID: packID)
        #expect(VersionedSkillCatalogIdentity.digest(bytes)
            == "00fa2cd8e58fa09725637b3e9ea9af381006452fb389459e2a3540c43549ac6d")
        let editions = try VersionedReviewedReferencePack.decode(bytes, packID: packID)
        #expect(editions.count == 7)
        #expect(Set(editions.map(\.guideID)) == [
            "reference-awesome-copilot-java-refactoring-extract-method",
            "reference-awesome-copilot-java-refactoring-remove-parameter",
            "reference-awesome-copilot-documentation-writer",
            "reference-awesome-copilot-swift-concurrency",
            "reference-awesome-copilot-swift-language",
            "reference-flutter-agent-plugins-flutter-apply-architecture-best-practices",
            "reference-flutter-agent-plugins-flutter-implement-json-serialization"
        ])
        let manifest = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            let provenance = try #require(row["provenance"] as? [String: Any])
            #expect(provenance["upstreamAuthorDeclared"] is NSNull)
            #expect(provenance["upstreamVersionDeclared"] is NSNull)
            #expect(provenance["runtimeVerification"] is NSNull)
            let review = try #require(provenance["independentReview"] as? [String: Any])
            #expect(review["status"] as? String == "accepted")
            #expect(edition.authorDeclared == "OpenAI Dot")
            #expect(edition.authorDeclared == provenance["localEditor"] as? String)
            #expect(edition.declaredRequirements == nil)
            let source = try #require(provenance["sourceBlob"] as? String)
            let licenseDigest = try #require(provenance["licenseSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == licenseDigest)
            guard case .reviewedBody(let body, let digest) = edition.content else {
                Issue.record("No exact reviewed body for \(edition.guideID)")
                continue
            }
            #expect(VersionedSkillCatalogIdentity.digest(body) == digest)
            #expect(edition.sourceRevision == "git-blob:" + source + ";editorial-body-sha256:" + digest)
            let rendered = try #require(String(data: body, encoding: .utf8))
            #expect(rendered.contains("OpenAI Dot") && rendered.contains(source))
            #expect(rendered.contains("не исполн"))
            guard case .ifAbsentOnInsert = edition.head else {
                Issue.record("Not a seed-only head for \(edition.guideID)")
                continue
            }
        }
    }

    @Test("Actual second reviewed pack adds 32 local engineering guides without replacing existing heads")
    func actualSecondApprovedPack() throws {
        let secondID = "reviewed-reference-pack-002"
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let descriptor = try #require(inventory.descriptors.first(where: { $0.id == secondID }))
        #expect(descriptor.editionCount == 32 && descriptor.logicalGuideCount == 32)
        #expect(inventory.editionCount >= 48 && inventory.logicalGuideCount >= 47)
        let bytes = try VersionedReviewedReferencePack.bundledData(packID: secondID)
        #expect(VersionedSkillCatalogIdentity.digest(bytes)
            == "8fc4f9793f694037d37b58c9e23498dce5ec676d24b0b555eda99de15ea07de3")
        let second = try VersionedReviewedReferencePack.decode(bytes, packID: secondID)
        #expect(Set(second.map(\.guideID)).count == 32)
        #expect(second.allSatisfy { $0.licenseID == "MIT" && $0.authorDeclared == "OpenAI Dot" })
        let seed = try VersionedManualSkillSeed.bundledEditions()
        let first = try VersionedReviewedReferencePack.bundledEditions(packID: packID)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        _ = try db.importReviewedSkillEditions(seed, expectedGeneration: generation)
        _ = try db.importReviewedSkillEditions(first, expectedGeneration: generation)
        let imported = try db.importReviewedSkillEditions(second, expectedGeneration: generation)
        #expect(imported.count == 32)
        #expect(imported.allSatisfy { $0.disposition == .inserted && $0.headChanged })
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 47)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NOT NULL") as? Int64 == 48)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 48)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 47)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        let repeated = try db.importReviewedSkillEditions(second, expectedGeneration: generation)
        #expect(repeated.map(\.editionID) == imported.map(\.editionID))
        #expect(repeated.allSatisfy { $0.disposition == .alreadyPresent && !$0.headChanged })
    }

    @Test("All initial approved packs plus seed persist exactly 139 guides and 140 editions in isolation")
    func actualCompleteInitialPackSet() throws {
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        let initialIDs = [
            "reviewed-reference-pack-001", "reviewed-reference-pack-002", "reviewed-reference-pack-003",
            "reviewed-reference-pack-004", "reviewed-reference-pack-005", "reviewed-reference-pack-006",
            "reviewed-reference-pack-007"
        ]
        let initial = inventory.descriptors.filter { initialIDs.contains($0.id) }
        #expect(initial.map(\.id) == initialIDs)
        #expect(initial.map(\.editionCount) == [7, 32, 45, 17, 14, 6, 10])
        #expect(inventory.editionCount >= 140 && inventory.logicalGuideCount >= 139)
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
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 139)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NOT NULL") as? Int64 == 140)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 140)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 139)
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

    @Test("Unknown ID and self-consistent fabricated content cannot enter the reviewed pack")
    func rejectsUnapprovedBytes() throws {
        let bytes = try VersionedReviewedReferencePack.bundledData(packID: packID)
        #expect(throws: VersionedReviewedReferencePack.PackError.unknownPack) {
            _ = try VersionedReviewedReferencePack.decode(bytes, packID: "unapproved-pack")
        }
        #expect(throws: VersionedReviewedReferencePack.PackError.oversizedManifest) {
            _ = try VersionedReviewedReferencePack.decode(Data(), packID: packID)
        }
        var manifest = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var rows = try #require(manifest["editions"] as? [[String: Any]])
        var content = try #require(rows[0]["content"] as? [String: Any])
        var provenance = try #require(rows[0]["provenance"] as? [String: Any])
        let digest = VersionedSkillCatalogIdentity.digest(Data("Synthetic replacement".utf8))
        content["markdownUTF8"] = "Synthetic replacement"
        content["expectedSHA256"] = digest
        rows[0]["content"] = content
        let source = try #require(provenance["sourceBlob"] as? String)
        rows[0]["sourceRevision"] = "git-blob:" + source + ";editorial-body-sha256:" + digest
        rows[0]["licenseNotice"] = "Synthetic license"
        provenance["licenseSHA256"] = VersionedSkillCatalogIdentity.digest(Data("Synthetic license".utf8))
        rows[0]["provenance"] = provenance
        manifest["editions"] = rows
        let changed = try JSONSerialization.data(withJSONObject: manifest)
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidManifest) {
            _ = try VersionedReviewedReferencePack.decode(changed, packID: packID)
        }
    }

    @Test("Actual seed plus approved pack import creates only 15 logical guides; cleared head stays cleared")
    func actualIsolatedImportAndReplay() throws {
        let seed = try VersionedManualSkillSeed.bundledEditions()
        let pack = try VersionedReviewedReferencePack.bundledEditions(packID: packID)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let first = try db.importReviewedSkillEditions(seed, expectedGeneration: generation)
        let second = try db.importReviewedSkillEditions(pack, expectedGeneration: generation)
        #expect(first.count == 9 && second.count == 7)
        #expect(first.allSatisfy { $0.disposition == .inserted })
        #expect(second.allSatisfy { $0.disposition == .inserted && $0.headChanged && $0.selectedAsCurrent })
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 15)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NOT NULL") as? Int64 == 16)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 16)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 15)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        let cleared = try #require(pack.first?.guideID)
        // Simulate an explicitly cleared preference in this synthetic in-memory database only.
        try sql.run("DELETE FROM versioned_skill_head WHERE guide_id=?", cleared)
        let repeated = try db.importReviewedSkillEditions(pack, expectedGeneration: generation)
        #expect(repeated.map(\.editionID) == second.map(\.editionID))
        #expect(repeated.allSatisfy { $0.disposition == .alreadyPresent && !$0.headChanged })
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head WHERE guide_id=?", cleared) as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 14)
    }

    @Test("Cross-pack preflight rejects exact identity/source conflicts and distinct-guide body aliases")
    func rejectsOverlap() throws {
        let pack = try VersionedReviewedReferencePack.bundledEditions(packID: packID)
        let first = try #require(pack.first)
        var duplicate = VersionedReviewedReferencePackIdentityRegistry()
        try duplicate.register(pack)
        #expect(throws: VersionedReviewedReferencePack.PackError.overlappingCatalogIdentity) {
            try duplicate.register([first])
        }

        var sourceDuplicate = VersionedReviewedReferencePackIdentityRegistry()
        try sourceDuplicate.register(pack)
        let sameSource = copy(first, guideID: "synthetic-source-alias", revision: first.sourceRevision)
        #expect(throws: VersionedReviewedReferencePack.PackError.overlappingCatalogIdentity) {
            try sourceDuplicate.register([sameSource])
        }

        var bodyDuplicate = VersionedReviewedReferencePackIdentityRegistry()
        try bodyDuplicate.register(pack)
        let sameBody = copy(first, guideID: "synthetic-body-alias", revision: "synthetic-different-source")
        #expect(throws: VersionedReviewedReferencePack.PackError.overlappingCatalogIdentity) {
            try bodyDuplicate.register([sameBody])
        }
    }

    @Test("Head preflight permits later history only without seed reactivation")
    func preservesInitialHeadBoundary() throws {
        let pack = try VersionedReviewedReferencePack.bundledEditions(packID: packID)
        let first = try #require(pack.first)
        var history = VersionedReviewedReferencePackIdentityRegistry()
        try history.register(pack)
        let later = copy(first, guideID: first.guideID, revision: "synthetic-new-version", head: .keep)
        try history.register([later])

        var repeatedHead = VersionedReviewedReferencePackIdentityRegistry()
        try repeatedHead.register(pack)
        let reselect = copy(first, guideID: first.guideID, revision: "synthetic-new-version")
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidInitialHead) {
            try repeatedHead.register([reselect])
        }

        var missingHead = VersionedReviewedReferencePackIdentityRegistry()
        let headless = copy(first, guideID: "synthetic-initial-headless", revision: first.sourceRevision, head: .keep)
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidInitialHead) {
            try missingHead.register([headless])
        }
    }

    private func copy(_ edition: VersionedSkillImportEdition, guideID: String, revision: String,
                      head: VersionedSkillImportHead = .ifAbsentOnInsert) -> VersionedSkillImportEdition {
        VersionedSkillImportEdition(
            guideID: guideID, versionLabel: "synthetic-test-2", sourceOrigin: edition.sourceOrigin,
            sourceLocator: edition.sourceLocator, sourceRevision: revision,
            licenseID: edition.licenseID, licenseNotice: edition.licenseNotice, authorDeclared: edition.authorDeclared,
            name: edition.name, summary: edition.summary, category: edition.category, tags: edition.tags,
            stack: edition.stack, declaredRequirements: edition.declaredRequirements,
            content: edition.content, head: head)
    }
}
