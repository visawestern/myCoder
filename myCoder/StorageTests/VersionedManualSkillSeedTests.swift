import Foundation
import Testing
import SQLite
@testable import MyCoderStorage

@Suite("Locally authored manual skill seed", .serialized)
struct VersionedManualSkillSeedTests {
    @Test("Actual bundled seed preserves all nine source editions of eight authored manuals")
    func actualBundledManualRecords() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let seed = try VersionedManualSkillSeed.bundledEditions(bundle: bundle)
        #expect(seed.count == 9)
        #expect(Set(seed.map(\.guideID)).count == 8)
        let url = try #require(bundle.url(forResource: "agent_resource_catalog", withExtension: "json")
            ?? bundle.url(forResource: "agent_resource_catalog", withExtension: "json", subdirectory: "Catalog"))
        let catalog = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let records = try #require(catalog["manualReferences"] as? [[String: Any]])
        #expect(records.count == 9)
        for edition in seed {
            let record = try #require(records.first {
                ($0["id"] as? String) == edition.guideID && ($0["version"] as? String) == edition.versionLabel
            })
            // Canonical local record digest survives unrelated catalog entries changing.
            let canonical = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
            #expect(edition.sourceRevision == "sha256:" + VersionedSkillCatalogIdentity.digest(canonical))
            #expect(edition.sourceOrigin == "github:visawestern/myCoder")
            let author = try #require(record["author"] as? String)
            let requirements = try #require(record["requirements"] as? [String])
            let tags = try #require(record["taskTags"] as? [String])
            let stack = try #require(record["stackTags"] as? [String])
            #expect(edition.authorDeclared == author)
            #expect(edition.declaredRequirements == requirements)
            #expect(edition.tags == tags)
            #expect(edition.stack == stack)
            #expect(edition.licenseID == "MIT")
            let notice = try #require(edition.licenseNotice)
            #expect(VersionedSkillCatalogIdentity.digest(Data(notice.utf8))
                == "1d5e91bf16824586608f525624346b605583791fc3ab67e21dc70a7e9e6529f0")
            guard case .reviewedBody(let bytes, let digest) = edition.content else {
                Issue.record("No reviewed body for \(edition.guideID)")
                continue
            }
            #expect(VersionedSkillCatalogIdentity.digest(bytes) == digest)
            let body = try #require(String(data: bytes, encoding: .utf8))
            for key in ["name", "description", "source", "author", "editedAt"] {
                let literal = try #require(record[key] as? String)
                #expect(body.contains(literal))
            }
            for requirement in edition.declaredRequirements ?? [] {
                #expect(body.contains(requirement))
            }
            let sections = try #require(record["guideSections"] as? [String: Any])
            for key in ["limitations", "qualityChecks"] {
                for literal in try #require(sections[key] as? [String]) {
                    #expect(body.contains(literal))
                }
            }
            let example = try #require(sections["example"] as? String)
            #expect(body.contains(example))
        }
    }

    @Test("Explicit seed import retains eight heads and both Swift editions; reimport is inert")
    func explicitIsolatedImport() throws {
        let seed = try VersionedManualSkillSeed.bundledEditions()
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        let first = try db.importReviewedSkillEditions(seed, expectedGeneration: generation,
            importedAt: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(first.count == 9 && first.allSatisfy { $0.disposition == .inserted })
        #expect(first.filter(\.headChanged).count == 8)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64 == 8)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE body_sha256 IS NOT NULL") as? Int64 == 9)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_body") as? Int64 == 9)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 8)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_verification") as? Int64 == 0)
        #expect(try selectedSwiftVersion(sql) == "1.1")
        let revision = try #require(sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id = 1") as? Int64)
        let repeated = try db.importReviewedSkillEditions(seed, expectedGeneration: generation,
            importedAt: Date(timeIntervalSince1970: 1_800_000_060))
        #expect(repeated.map(\.editionID) == first.map(\.editionID))
        #expect(repeated.allSatisfy { $0.disposition == .alreadyPresent && !$0.headChanged })
        #expect(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id = 1") as? Int64 == revision)
        #expect(try selectedSwiftVersion(sql) == "1.1")
    }

    @Test("Explicit initial seeding does not replace an already selected historical edition")
    func seedRetainsExistingHead() throws {
        let seed = try VersionedManualSkillSeed.bundledEditions()
        let historical = try #require(seed.first {
            $0.guideID == "manual-swift-architecture-planning" && $0.versionLabel == "1.0"
        })
        let selected = VersionedSkillImportEdition(
            guideID: historical.guideID, versionLabel: historical.versionLabel, sourceOrigin: historical.sourceOrigin,
            sourceLocator: historical.sourceLocator, sourceRevision: historical.sourceRevision,
            licenseID: historical.licenseID, licenseNotice: historical.licenseNotice, authorDeclared: historical.authorDeclared,
            name: historical.name, summary: historical.summary, category: historical.category, tags: historical.tags,
            stack: historical.stack, declaredRequirements: historical.declaredRequirements,
            content: historical.content, head: .ifAbsent)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let sql = try #require(db.db)
        _ = try db.importReviewedSkillEditions([selected], expectedGeneration: generation)
        #expect(try selectedSwiftVersion(sql) == "1.0")
        _ = try db.importReviewedSkillEditions(seed, expectedGeneration: generation)
        #expect(try selectedSwiftVersion(sql) == "1.0")
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition WHERE guide_id = ?", historical.guideID) as? Int64 == 2)
        #expect(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64 == 8)
    }

    @Test("Manifest rejects changed body/source hashes, replacement permission and duplicate edition identity")
    func rejectsMalformedSeed() throws {
        let data = try VersionedManualSkillSeed.bundledData()
        let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(original["editions"] as? [[String: Any]])
        for field in ["markdownUTF8", "expectedSHA256"] {
            var changed = rows
            var content = try #require(changed[0]["content"] as? [String: Any])
            content[field] = "altered"
            changed[0]["content"] = content
            try refuses(original, rows: changed)
        }
        for (field, value) in [("sourceRevision", "latest"), ("head", "replace"), ("licenseNotice", "unknown")] {
            var changed = rows
            changed[0][field] = value
            try refuses(original, rows: changed)
        }
        var duplicate = rows
        duplicate[1] = rows[0]
        try refuses(original, rows: duplicate)
    }

    @Test("Self-consistent invented metadata and body hashes cannot replace the exact reviewed manifest")
    func rejectsSelfConsistentUnapprovedManifest() throws {
        let data = try VersionedManualSkillSeed.bundledData()
        let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rows = try #require(original["editions"] as? [[String: Any]])
        var content = try #require(rows[0]["content"] as? [String: Any])
        var provenance = try #require(rows[0]["provenance"] as? [String: Any])
        let replacement = "Synthetic unapproved material"
        content["markdownUTF8"] = replacement
        content["expectedSHA256"] = VersionedSkillCatalogIdentity.digest(Data(replacement.utf8))
        rows[0]["content"] = content
        let fictionalNotice = "Synthetic unapproved license claim"
        rows[0]["licenseNotice"] = fictionalNotice
        provenance["licenseSHA256"] = VersionedSkillCatalogIdentity.digest(Data(fictionalNotice.utf8))
        let fakeRecord = VersionedSkillCatalogIdentity.digest(Data("synthetic changed source".utf8))
        provenance["canonicalRecordSHA256"] = fakeRecord
        rows[0]["sourceRevision"] = "sha256:" + fakeRecord
        rows[0]["authorDeclared"] = "Synthetic unapproved author"
        rows[0]["provenance"] = provenance
        try refuses(original, rows: rows)
    }

    private func refuses(_ original: [String: Any], rows: [[String: Any]]) throws {
        var altered = original
        altered["editions"] = rows
        let bytes = try JSONSerialization.data(withJSONObject: altered)
        #expect(throws: VersionedManualSkillSeed.SeedError.invalidManifest) {
            _ = try VersionedManualSkillSeed.decode(bytes)
        }
    }

    private func selectedSwiftVersion(_ sql: Connection) throws -> String? {
        try sql.scalar("""
            SELECT e.version_label FROM versioned_skill_head h
            JOIN versioned_skill_edition e ON e.edition_id=h.edition_id AND e.guide_id=h.guide_id
            WHERE h.guide_id=?
            """, "manual-swift-architecture-planning") as? String
    }
}
