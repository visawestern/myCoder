import Foundation
import Testing
import SQLite
@testable import MyCoderStorage

@Suite("Approved Apache legal artifact edition integration", .serialized)
struct VersionedReviewedApachePackTests {
    private let packID = "reviewed-reference-pack-034"

    @Test("All 45 exact isolated Kotlin editions have complete associated LICENSE and required NOTICE bytes")
    func allExactLegalReceipts() throws {
        let data = try VersionedReviewedReferencePack.bundledData(packID: packID)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "e0ca587663893f389e92555044a0439c24f1bb2830445c864070344b94815f67")
        let proposals = try VersionedReviewedReferencePack.decode(data, packID: packID)
        #expect(proposals.count == 45 && Set(proposals.map(\.guideID)).count == 45)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let imported = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
        #expect(imported.count == 45 && imported.allSatisfy { $0.disposition == .inserted && $0.headChanged })
        let changesBeforeReads = sql.totalChanges
        var sources: [String: Int] = [:]
        var fullArtifacts = 0
        for (proposal, importedRow) in zip(proposals, imported) {
            guard case .reviewedBody(_, let digest) = proposal.content else {
                Issue.record("Expected reviewed exact body")
                continue
            }
            let selected = try #require(try db.readVersionedSkillEditionBody(guideID: proposal.guideID,
                editionID: importedRow.editionID, expectedDigest: digest, expectedGeneration: generation))
            let receipts = try VersionedReviewedReferencePack.bundledLegalArtifacts(for: selected)
            sources[proposal.sourceOrigin, default: 0] += 1
            fullArtifacts += receipts.count
            let expected = VersionedReviewedLegalArtifacts.approvedDescriptors.filter {
                proposal.sourceOrigin == "github:" + $0.sourceRepo
            }
            #expect(receipts.map(\.descriptor) == expected)
            #expect(proposal.licenseID == "Apache-2.0" && selected.licenseNotice == proposal.licenseNotice)
            for receipt in receipts {
                #expect(receipt.utf8.count == receipt.descriptor.byteCount)
                #expect(Data(receipt.text.utf8) == receipt.utf8)
                #expect(VersionedSkillCatalogIdentity.digest(receipt.utf8) == receipt.descriptor.sha256)
                if receipt.descriptor.kind == .license {
                    #expect(receipt.utf8.count > VersionedSkillCatalogLimits.licenseNoticeBytes)
                } else {
                    #expect(receipt.id == "kotlinx-coroutines-apache-notice")
                    #expect(receipt.utf8.count == 452)
                }
            }
            if proposal.sourceOrigin == "github:Kotlin/kotlinx.coroutines" {
                #expect(receipts.map(\.descriptor.kind) == [.license, .notice])
            } else {
                #expect(receipts.map(\.descriptor.kind) == [.license])
            }
        }
        #expect(sources == ["github:JetBrains/kotlin-web-site": 30, "github:Kotlin/kotlinx.coroutines": 11,
                            "github:android/nowinandroid": 3, "github:androidx/androidx": 1])
        #expect(fullArtifacts == 56)
        #expect(sql.totalChanges == changesBeforeReads)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 45)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        let revision = try #require(sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64)
        let repeated = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
        #expect(repeated.map(\.editionID) == imported.map(\.editionID))
        #expect(repeated.allSatisfy { $0.disposition == .alreadyPresent && !$0.headChanged })
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64 == revision)
    }

    @Test("A changed saved body or compact notice cannot borrow an approved Apache edition's complete texts")
    func exactReceiptMismatch() throws {
        let proposals = try VersionedReviewedReferencePack.bundledEditions(packID: packID)
        let proposal = try #require(proposals.first)
        guard case .reviewedBody(_, let digest) = proposal.content else {
            Issue.record("Expected reviewed exact body")
            return
        }
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let receipts = try db.importReviewedSkillEditions([proposal], expectedGeneration: generation)
        let editionID = try #require(receipts.first?.editionID)
        let selected = try #require(try db.readVersionedSkillEditionBody(guideID: proposal.guideID,
            editionID: editionID, expectedDigest: digest, expectedGeneration: generation))
        #expect(!(try VersionedReviewedReferencePack.bundledLegalArtifacts(for: selected)).isEmpty)
        let changedBody = VersionedSkillEditionBody(edition: selected.edition, markdown: selected.markdown + "\n",
            bodySHA256: selected.bodySHA256, licenseNotice: selected.licenseNotice,
            verifications: selected.verifications, hasMoreVerifications: selected.hasMoreVerifications,
            hasInvalidVerificationRecords: selected.hasInvalidVerificationRecords,
            generation: selected.generation, catalogRevision: selected.catalogRevision)
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidManifest) {
            _ = try VersionedReviewedReferencePack.bundledLegalArtifacts(for: changedBody)
        }
        let changedNotice = VersionedSkillEditionBody(edition: selected.edition, markdown: selected.markdown,
            bodySHA256: selected.bodySHA256, licenseNotice: "Unrelated attribution",
            verifications: selected.verifications, hasMoreVerifications: selected.hasMoreVerifications,
            hasInvalidVerificationRecords: selected.hasInvalidVerificationRecords,
            generation: selected.generation, catalogRevision: selected.catalogRevision)
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidManifest) {
            _ = try VersionedReviewedReferencePack.bundledLegalArtifacts(for: changedNotice)
        }
    }
}
