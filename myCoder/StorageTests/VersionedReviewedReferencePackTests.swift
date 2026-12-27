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

    @Test("All initial approved packs plus seed persist exactly 890 guides and 891 editions in isolation")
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
            "reviewed-reference-pack-031"
        ]
        let initial = inventory.descriptors.filter { initialIDs.contains($0.id) }
        #expect(initial.map(\.id) == initialIDs)
        #expect(initial.map(\.editionCount) == [7, 32, 45, 17, 14, 6, 10, 11, 37, 7, 38, 8, 31, 24, 43, 45, 38, 47, 40, 5, 32, 46, 38, 40, 22, 18, 37, 28, 40, 46, 30])
        #expect(inventory.editionCount >= 891 && inventory.logicalGuideCount >= 890)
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
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 890)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NOT NULL") as? Int64 == 891)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 891)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 890)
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

    @Test("Approved attributed notices preserve distinct raw license and stored notice hashes")
    func actualAttributedNoticePack() throws {
        let id = "reviewed-reference-pack-008"
        let data = try VersionedReviewedReferencePack.bundledData(packID: id)
        #expect(VersionedSkillCatalogIdentity.digest(data)
            == "c42f07d5a57b3a3321febd7f2a09f48779e585b1d0d30b2b3f52ba322a0696d7")
        let editions = try VersionedReviewedReferencePack.decode(data, packID: id)
        #expect(editions.count == 11)
        #expect(editions.filter { $0.licenseID == "CC-BY-4.0" }.count == 10)
        #expect(editions.filter { $0.licenseID == "MIT" }.count == 1)
        let manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(manifest["editions"] as? [[String: Any]])
        for (row, edition) in zip(rows, editions) {
            let p = try #require(row["provenance"] as? [String: Any])
            let raw = try #require(p["licenseSHA256"] as? String)
            let stored = try #require(p["licenseNoticeSHA256"] as? String)
            let notice = try #require(edition.licenseNotice)
            #expect(raw != stored)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
            #expect(edition.authorDeclared == "OpenAI Dot")
            #expect(notice.contains("https://github.com/"))
            if edition.licenseID == "CC-BY-4.0" {
                #expect(raw == "61b098d905d9799fc4f4625b476dac117630a1740a02e032594ff2fccbbb6206")
                #expect(notice.contains("https://creativecommons.org/licenses/by/4.0/"))
            } else {
                #expect(raw == "d6223684f3dccee7f72cf51a3272db01fe1c5bc3e3a06c39f367517ed112a742")
                #expect(notice.contains("MIT License") && notice.contains("Copyright (c) 2020 Point-Free, Inc."))
            }
        }
        try rejectsModifiedAttributedNotice(data, packID: id)
    }

    private func rejectsModifiedAttributedNotice(_ data: Data, packID: String) throws {
        var manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try #require(manifest["editions"] as? [[String: Any]])
        var provenance = try #require(rows[0]["provenance"] as? [String: Any])
        let bogusNotice = "Synthetic unapproved attribution"
        rows[0]["licenseNotice"] = bogusNotice
        provenance["licenseNoticeSHA256"] = VersionedSkillCatalogIdentity.digest(Data(bogusNotice.utf8))
        rows[0]["provenance"] = provenance
        manifest["editions"] = rows
        let changed = try JSONSerialization.data(withJSONObject: manifest)
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidManifest) {
            _ = try VersionedReviewedReferencePack.decode(changed, packID: packID)
        }
    }

    @Test("Approved pandas sections retain exact distinct locators, source rows and rights receipts")
    func actualAnchoredPandasPacks() throws {
        let ids = ["reviewed-reference-pack-009", "reviewed-reference-pack-010"]
        let expectedCounts = [37, 7]
        let digests = [
            "667e8c923b0f7f00b42b8e61e56c5ff12808eaaca63783277357c36ebb66cd06",
            "ab76cb2614e6724e3bd3fab9e1366909c55797f479af3627697f0c412b5b0d3c"
        ]
        var locators = Set<String>()
        var paths = Set<String>()
        for (index, id) in ids.enumerated() {
            let bytes = try VersionedReviewedReferencePack.bundledData(packID: id)
            #expect(VersionedSkillCatalogIdentity.digest(bytes) == digests[index])
            let editions = try VersionedReviewedReferencePack.decode(bytes, packID: id)
            #expect(editions.count == expectedCounts[index])
            let manifest = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let rows = try #require(manifest["editions"] as? [[String: Any]])
            for (row, edition) in zip(rows, editions) {
                let source = try #require(row["provenance"] as? [String: Any])
                let path = try #require(source["path"] as? String)
                let anchor = try #require(source["sourceAnchor"] as? String)
                let line = try #require(source["sourceAnchorStartLine"] as? Int)
                let section = try #require(source["sourceAnchorSectionSHA256"] as? String)
                let notice = try #require(edition.licenseNotice)
                #expect(edition.sourceLocator == path + "#" + anchor)
                #expect(line > 0 && VersionedSkillCatalogIdentity.validDigest(section))
                #expect(edition.licenseID == "BSD-3-Clause")
                #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                    == "533eb6d0b98e5be3ddd12dce97be35dd11282f5c47cdf8d08c81756fd5d70a26")
                #expect(source["upstreamVersionDeclared"] as? String == "2.3.3")
                let uniqueLocator = locators.insert(edition.sourceLocator).inserted
                #expect(uniqueLocator)
                _ = paths.insert(path)
            }
        }
        #expect(locators.count == 44)
        #expect(paths.count < locators.count)
        let original = try VersionedReviewedReferencePack.bundledData(packID: ids[0])
        try rejectsModifiedSection(original, packID: ids[0])
    }

    private func rejectsModifiedSection(_ data: Data, packID: String) throws {
        var manifest = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try #require(manifest["editions"] as? [[String: Any]])
        var source = try #require(rows[0]["provenance"] as? [String: Any])
        let path = try #require(source["path"] as? String)
        source["sourceAnchor"] = "synthetic.other-section"
        source["sourceAnchorSectionSHA256"] = VersionedSkillCatalogIdentity.digest(Data("not a reviewed section".utf8))
        rows[0]["sourceLocator"] = path + "#synthetic.other-section"
        rows[0]["provenance"] = source
        manifest["editions"] = rows
        let changed = try JSONSerialization.data(withJSONObject: manifest)
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidManifest) {
            _ = try VersionedReviewedReferencePack.decode(changed, packID: packID)
        }
    }

    @Test("Approved PSF documentation stores applicable complete notice separately from raw repository license")
    func actualPSFNoticePacks() throws {
        let ids = ["reviewed-reference-pack-011", "reviewed-reference-pack-012"]
        let counts = [38, 8]
        let digests = ["aa8d90d25d87f7bac03008381d1c96817a88f425d2a095102b5546f3d9bd079e", "3da5a92bd3a3f9c6ba2d57a54a1e8cbca3c308561bebed52a8131f138c7ccb97"]
        for (index, id) in ids.enumerated() {
            let bytes = try VersionedReviewedReferencePack.bundledData(packID: id)
            #expect(VersionedSkillCatalogIdentity.digest(bytes) == digests[index])
            let editions = try VersionedReviewedReferencePack.decode(bytes, packID: id)
            #expect(editions.count == counts[index])
            let manifest = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let rows = try #require(manifest["editions"] as? [[String: Any]])
            for (row, edition) in zip(rows, editions) {
                let source = try #require(row["provenance"] as? [String: Any])
                let raw = try #require(source["licenseSHA256"] as? String)
                let stored = try #require(source["licenseNoticeSHA256"] as? String)
                let notice = try #require(edition.licenseNotice)
                #expect(raw == "78b12c3a81360b357002334f0e70ea0e92eebf7a9b358805c03c48484945f3bb")
                #expect(stored == "018bb8be8699b84bd2357128c7f1bd7d77af6ce5bbac143cb0cabb9a8ca3031d")
                #expect(raw != stored)
                #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
                #expect(edition.licenseID == "PSF-2.0")
                #expect(notice.contains("PYTHON SOFTWARE FOUNDATION LICENSE VERSION 2"))
                #expect(notice.contains("Copyright (c) 2001-2024 Python Software Foundation"))
                #expect(source["upstreamReleaseRef"] as? String == "v3.13.0")
            }
        }
    }

    @Test("Reviewed CC-BY packs preserve exact raw rights evidence and separate attributed notices")
    func actualLaterAttributionPacks() throws {
        let ids = ["reviewed-reference-pack-013", "reviewed-reference-pack-014", "reviewed-reference-pack-015"]
        let counts = [31, 24, 43]
        let digests = [
            "0a0d767a6d0877d80e71bc41c0e100a4ce4c82453a0a4f9b55a5c3d7f4c09f16",
            "4148b07bcf732d8b477dff889d589c025156d2ad8831b0f39891933b0638e83f",
            "256c4673b2ef5b4d86f58b526352fc302dce6329387041a6d160a3a01f34a9b9"
        ]
        var policyDeclarations = 0
        var explicitHeaders = 0
        for (index, id) in ids.enumerated() {
            let bytes = try VersionedReviewedReferencePack.bundledData(packID: id)
            #expect(VersionedSkillCatalogIdentity.digest(bytes) == digests[index])
            let editions = try VersionedReviewedReferencePack.decode(bytes, packID: id)
            #expect(editions.count == counts[index])
            let manifest = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let rows = try #require(manifest["editions"] as? [[String: Any]])
            for (row, edition) in zip(rows, editions) {
                let p = try #require(row["provenance"] as? [String: Any])
                let raw = try #require(p["licenseSHA256"] as? String)
                let stored = try #require(p["licenseNoticeSHA256"] as? String)
                let notice = try #require(edition.licenseNotice)
                #expect(raw != stored && VersionedSkillCatalogIdentity.digest(Data(notice.utf8)) == stored)
                #expect(edition.licenseID == "CC-BY-4.0")
                #expect(notice.contains("https://creativecommons.org/licenses/by/4.0/"))
                if index == 0 {
                    switch p["licenseEvidenceKind"] as? String ?? "" {
                    case "repository-policy-statement": policyDeclarations += 1
                    case "per-file-spdx-header":
                        explicitHeaders += 1
                        #expect(p["licensePath"] as? String == p["path"] as? String)
                        #expect(p["licenseBlob"] as? String == p["sourceBlob"] as? String)
                        #expect(raw == p["sourceSHA256"] as? String)
                    default: Issue.record("Missing explicit rights evidence kind")
                    }
                } else if index == 1 {
                    #expect(raw == "edfd2f7d4b99623a99ae13a1336dcdaf7d1bc6f32882a85c81e491e0538462c7")
                    #expect(p["documentationLicenseReferencePath"] as? String == "LICENSE.md")
                    #expect(notice.contains("Copyright © The Turing Way Community"))
                    #expect(row["guidanceExcerptCandidate"] == nil)
                } else {
                    #expect(raw == "d6239afa918961b465b07bf7411cbe34ff6685854f58553db7966f4881a0211f")
                }
            }
        }
        #expect(policyDeclarations == 25 && explicitHeaders == 6)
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
