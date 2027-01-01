import Foundation
import MyCoderStorageTestSupport
import Testing
@testable import MyCoderStorage

@Suite("Complete fixed legal texts", .serialized)
struct VersionedReviewedLegalArtifactsTests {
    private typealias Artifacts = VersionedReviewedLegalArtifacts

    @Test("Actual five full upstream texts include four licenses exceeding the per-edition notice cap")
    func exactBundledTexts() throws {
        let descriptors = Artifacts.approvedDescriptors
        #expect(descriptors.count == 5)
        #expect(descriptors.filter { $0.kind == .license && $0.byteCount > VersionedSkillCatalogLimits.licenseNoticeBytes }.count == 4)
        #expect(descriptors.filter { $0.kind == .notice }.count == 1)
        for item in descriptors {
            let ref = Artifacts.Reference(id: item.id, sha256: item.sha256)
            let receipt = try Artifacts.read(ref)
            #expect(receipt.descriptor == item)
            #expect(receipt.utf8.count == item.byteCount)
            #expect(receipt.utf8 == Data(receipt.text.utf8))
            #expect(VersionedSkillCatalogIdentity.digest(receipt.utf8) == item.sha256)
        }
        try Artifacts.preflight(Set(descriptors.map(\.id)))
    }

    @Test("Exact complete byte identity rejects truncation, content substitution, and caller-selected paths")
    func rejectsTampering() throws {
        let item = try #require(Artifacts.approvedDescriptors.first)
        let ref = Artifacts.Reference(id: item.id, sha256: item.sha256)
        let original = try Artifacts.read(ref)
        let shortened = Data(original.utf8.dropLast())
        #expect(throws: Artifacts.ArtifactError.invalidResource) {
            _ = try Artifacts.validate(shortened, for: ref)
        }
        var changed = original.utf8
        changed[changed.startIndex] ^= 1
        #expect(throws: Artifacts.ArtifactError.invalidResource) {
            _ = try Artifacts.validate(changed, for: ref)
        }
        let another = try #require(Artifacts.approvedDescriptors.last)
        let wrong = Artifacts.Reference(id: item.id, sha256: another.sha256)
        #expect(throws: Artifacts.ArtifactError.unapprovedIdentity) {
            _ = try Artifacts.read(wrong)
        }
        let path = Artifacts.Reference(id: "../LICENSE", sha256: item.sha256)
        #expect(throws: Artifacts.ArtifactError.unapprovedIdentity) {
            _ = try Artifacts.read(path)
        }
    }

    @Test("Coroutine license and section 4d NOTICE are both required even when a caller omits one")
    func bothLicenseAndNoticeRequired() throws {
        let items = Artifacts.approvedDescriptors.filter { $0.sourceRepo == "Kotlin/kotlinx.coroutines" }
        let license = try #require(items.first(where: { $0.kind == .license }))
        let notice = try #require(items.first(where: { $0.kind == .notice }))
        let ids = Set(items.map(\.id))
        let refs = items.map { Artifacts.Reference(id: $0.id, sha256: $0.sha256) }
        let attribution = items.map { $0.id + " " + $0.sha256 }.joined(separator: "\n")
        let rights = Artifacts.EditionRights(licenseID: license.licenseID, sourceRepo: license.sourceRepo,
            sourceCommit: license.sourceCommit, licensePath: license.sourcePath, licenseBlob: license.sourceBlob,
            licenseSHA256: license.sha256, storedNotice: attribution)
        let matched = try Artifacts.references(for: rights, declared: refs, allowedArtifactIDs: ids)
        #expect(matched == refs)
        let full = try matched.map { try Artifacts.read($0) }
        #expect(full.map(\.descriptor.kind) == [.license, .notice])
        #expect(full[0].utf8.count == 11_398 && full[1].utf8.count == 452)
        #expect(full[1].descriptor.sha256 == "1ab6de67ef738bffae63f9aa6a8798a35e87341c83ea28d09c8dc8ca6993232a")
        #expect(throws: Artifacts.ArtifactError.mismatchedEdition) {
            _ = try Artifacts.references(for: rights, declared: [refs[0]], allowedArtifactIDs: ids)
        }
        #expect(throws: Artifacts.ArtifactError.mismatchedEdition) {
            _ = try Artifacts.references(for: rights, declared: [refs[0]], allowedArtifactIDs: [license.id])
        }
        #expect(throws: Artifacts.ArtifactError.mismatchedEdition) {
            try Artifacts.preflight([license.id])
        }
        #expect(throws: Artifacts.ArtifactError.mismatchedEdition) {
            try Artifacts.preflight([notice.id])
        }
    }

    @Test("Foreign, missing or falsely labelled declarations do not authorize bundled text")
    func exactSourceBinding() throws {
        let item = try #require(Artifacts.approvedDescriptors.first)
        let ref = Artifacts.Reference(id: item.id, sha256: item.sha256)
        let attribution = item.id + " " + item.sha256
        let foreign = Artifacts.EditionRights(licenseID: item.licenseID, sourceRepo: item.sourceRepo,
            sourceCommit: String(repeating: "0", count: 40), licensePath: item.sourcePath,
            licenseBlob: item.sourceBlob, licenseSHA256: item.sha256, storedNotice: attribution)
        #expect(throws: Artifacts.ArtifactError.mismatchedEdition) {
            _ = try Artifacts.references(for: foreign, declared: [ref], allowedArtifactIDs: [item.id])
        }
        let wrongPath = Artifacts.EditionRights(licenseID: item.licenseID, sourceRepo: item.sourceRepo,
            sourceCommit: item.sourceCommit, licensePath: "README.md", licenseBlob: item.sourceBlob,
            licenseSHA256: item.sha256, storedNotice: attribution)
        #expect(throws: Artifacts.ArtifactError.mismatchedEdition) {
            _ = try Artifacts.references(for: wrongPath, declared: [ref], allowedArtifactIDs: [item.id])
        }
        let noAttribution = Artifacts.EditionRights(licenseID: item.licenseID, sourceRepo: item.sourceRepo,
            sourceCommit: item.sourceCommit, licensePath: item.sourcePath, licenseBlob: item.sourceBlob,
            licenseSHA256: item.sha256, storedNotice: "License declared but complete artifact not identified")
        #expect(throws: Artifacts.ArtifactError.mismatchedEdition) {
            _ = try Artifacts.references(for: noAttribution, declared: [ref], allowedArtifactIDs: [item.id])
        }
        let ordinary = Artifacts.EditionRights(licenseID: "MIT", sourceRepo: "synthetic/reference",
            sourceCommit: String(repeating: "a", count: 40), licensePath: "LICENSE",
            licenseBlob: String(repeating: "b", count: 40), licenseSHA256: String(repeating: "c", count: 64),
            storedNotice: "Complete fixture notice")
        #expect(try Artifacts.references(for: ordinary, declared: [], allowedArtifactIDs: []).isEmpty)
    }

    @Test("An actual pinned edition matches only its exact saved source/body/notice; ordinary rights stay unchanged")
    func selectedEditionIdentity() throws {
        let id = "reviewed-reference-pack-001"
        let bytes = try VersionedReviewedReferencePack.bundledData(packID: id)
        let manifest = try JSONDecoder().decode(VersionedReviewedReferencePack.Manifest.self, from: bytes)
        let rows = try VersionedReviewedReferencePack.decode(bytes, packID: id)
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let inserted = try db.importReviewedSkillEditions(rows, expectedGeneration: generation)
        let first = try #require(manifest.editions.first)
        let firstID = try #require(inserted.first?.editionID)
        let digest = first.content.expectedSHA256
        let selected = try #require(try db.readVersionedSkillEditionBody(guideID: first.guideID,
            editionID: firstID, expectedDigest: digest, expectedGeneration: generation))
        #expect(VersionedReviewedReferencePack.matchesSelectedLegalEdition(first, selected))
        let second = manifest.editions[1]
        #expect(!VersionedReviewedReferencePack.matchesSelectedLegalEdition(second, selected))
        let differentText = VersionedSkillEditionBody(edition: selected.edition,
            markdown: selected.markdown + "\n", bodySHA256: selected.bodySHA256,
            licenseNotice: selected.licenseNotice, verifications: selected.verifications,
            hasMoreVerifications: selected.hasMoreVerifications,
            hasInvalidVerificationRecords: selected.hasInvalidVerificationRecords,
            generation: selected.generation, catalogRevision: selected.catalogRevision)
        #expect(!VersionedReviewedReferencePack.matchesSelectedLegalEdition(first, differentText))
        let differentNotice = VersionedSkillEditionBody(edition: selected.edition,
            markdown: selected.markdown, bodySHA256: selected.bodySHA256,
            licenseNotice: "Different notice", verifications: selected.verifications,
            hasMoreVerifications: selected.hasMoreVerifications,
            hasInvalidVerificationRecords: selected.hasInvalidVerificationRecords,
            generation: selected.generation, catalogRevision: selected.catalogRevision)
        #expect(!VersionedReviewedReferencePack.matchesSelectedLegalEdition(first, differentNotice))
        #expect(try VersionedReviewedReferencePack.bundledLegalArtifacts(for: selected).isEmpty)
    }

    @Test("Synthetic unapproved Apache edition cannot select a bundled legal text merely by declaring it")
    func unapprovedEditionUnavailable() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let body = Data("Synthetic local legal-link refusal fixture".utf8)
        let digest = VersionedSkillCatalogIdentity.digest(body)
        let edition = VersionedSkillImportEdition(guideID: "fixture-unknown-apache", versionLabel: "fixture-1",
            sourceOrigin: "github:Kotlin/kotlinx.coroutines", sourceLocator: "fixture",
            sourceRevision: "fixture-revision", licenseID: "Apache-2.0",
            licenseNotice: "Synthetic declared license, no approved pack", name: "Fixture",
            summary: "Only negative selected legal receipt", category: "fixture",
            tags: ["fixture"], stack: nil, declaredRequirements: nil,
            content: .reviewedBody(markdownUTF8: body, expectedSHA256: digest), head: .keep)
        let receipts = try db.importReviewedSkillEditions([edition], expectedGeneration: generation)
        let id = try #require(receipts.first?.editionID)
        let selected = try #require(try db.readVersionedSkillEditionBody(guideID: edition.guideID,
            editionID: id, expectedDigest: digest, expectedGeneration: generation))
        #expect(throws: VersionedReviewedReferencePack.PackError.invalidManifest) {
            _ = try VersionedReviewedReferencePack.bundledLegalArtifacts(for: selected)
        }
    }

    @Test("An isolated empty bundle cannot supply an approved legal resource by name alone")
    func missingResourceRefuses() throws {
        let fm = FileManager.default
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("mycoder-legal-fixture-" + UUID().uuidString + ".bundle")
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) } // best-effort: only this uniquely created empty test fixture
        let info: [String: Any] = ["CFBundleIdentifier": "local.mycoder.fixture.legal", "CFBundlePackageType": "BNDL"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try #require(Bundle(url: root))
        let item = try #require(Artifacts.approvedDescriptors.first)
        let reference = Artifacts.Reference(id: item.id, sha256: item.sha256)
        #expect(throws: Artifacts.ArtifactError.missingResource) {
            _ = try Artifacts.read(reference, bundle: bundle)
        }
    }

}
