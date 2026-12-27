import Foundation

/// Explicitly decodes only the shipped, locally authored manual-reference
/// seed. Nothing here selects a skill for a task, starts an agent, installs
/// resources, calls external services, or writes a database.
package enum VersionedManualSkillSeed {
    package enum SeedError: Error, Equatable {
        case missingResource
        case oversizedManifest
        case invalidManifest
    }

    private static let resource = "versioned_manual_skill_seed"
    private static let sourceOrigin = "github:visawestern/myCoder"
    private static let sourcePath = "myCoder/Sources/Storage/Resources/Catalog/agent_resource_catalog.json"
    private static let maxSeedBytes = 524_288
    // Approval applies to these exact reviewed bundled bytes, not to a
    // caller's self-consistent but invented hashes or metadata.
    private static let reviewedManifestSHA256 = "5294696e47c2ea561f7a1f59acb79947e7e660e0eac5a73cc050c9cdf5fe0a0e"
    private static let maxEditions = 32
    private typealias Identity = VersionedSkillCatalogIdentity

    private struct Manifest: Decodable {
        let format: String
        let logicalGuideCount: Int
        let editionCount: Int
        let editions: [Edition]
    }

    private struct Content: Decodable {
        let kind: String
        let markdownUTF8: String
        let expectedSHA256: String
    }

    private struct Provenance: Decodable {
        let catalogCommit: String
        let catalogBlob: String
        let canonicalRecordSHA256: String
        let licensePath: String
        let licenseBlob: String
        let licenseSHA256: String
        let declaredEditedAt: String
        let originalSource: String
        let compatibilityEvidence: String?
    }

    private struct Edition: Decodable {
        let guideID: String
        let versionLabel: String
        let sourceOrigin: String
        let sourceLocator: String
        let sourceRevision: String
        let licenseID: String
        let licenseNotice: String
        let authorDeclared: String
        let name: String
        let summary: String
        let category: String
        let tags: [String]
        let stack: [String]
        let declaredRequirements: [String]
        let content: Content
        let head: String
        let provenance: Provenance
    }

    /// - Input: the application's own Storage bundle.
    /// - Output: exact read-only seed bytes, or a bounded error.
    /// - What: locates only the fixed local reviewed manifest resource.
    /// - Dependencies: Bundle URL, file size and Data.
    package static func bundledData(bundle: Bundle = AgentResourceCatalog.catalogBundle) throws -> Data {
        guard let url = bundle.url(forResource: resource, withExtension: "json")
                ?? bundle.url(forResource: resource, withExtension: "json", subdirectory: "Catalog") else {
            throw SeedError.missingResource
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0, size <= maxSeedBytes else {
            throw SeedError.oversizedManifest
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maxSeedBytes else { throw SeedError.oversizedManifest }
        return data
    }

    /// - Input: the application's own bundled seed, never a remote URL.
    /// - Output: proposals suitable for an explicit reviewed import.
    /// - What: decodes but does not import or automatically select content.
    /// - Dependencies: pure decoder and fixed resource lookup.
    package static func bundledEditions(bundle: Bundle = AgentResourceCatalog.catalogBundle)
        throws -> [VersionedSkillImportEdition] {
        try decode(bundledData(bundle: bundle))
    }

    /// - Input: the exact pinned reviewed manifest bytes.
    /// - Output: bounded reviewed import proposals in their declared order.
    /// - What: rejects any unapproved bytes, malformed/duplicate editions,
    ///   missing exact body/source digest, and head replacement. The declared
    ///   initial head is selected only when the corresponding edition is inserted.
    /// - Dependencies: JSONDecoder and shared import validation.
    package static func decode(_ data: Data) throws -> [VersionedSkillImportEdition] {
        guard !data.isEmpty, data.count <= maxSeedBytes else { throw SeedError.oversizedManifest }
        guard Identity.digest(data) == reviewedManifestSHA256 else { throw SeedError.invalidManifest }
        let manifest: Manifest
        do { manifest = try JSONDecoder().decode(Manifest.self, from: data) }
        catch { throw SeedError.invalidManifest }
        guard manifest.format == "mycoder-manual-skill-seed-v1",
              (1...maxEditions).contains(manifest.editions.count),
              manifest.editionCount == manifest.editions.count else { throw SeedError.invalidManifest }
        var keys = Set<String>()
        var sourceKeys = Set<String>()
        var guideIDs = Set<String>()
        var initialHeads = Set<String>()
        var result: [VersionedSkillImportEdition] = []
        for row in manifest.editions {
            let proposal = try validated(row)
            guard keys.insert(row.guideID + "@" + row.versionLabel).inserted,
                  sourceKeys.insert(row.sourceLocator + "\u{0}" + row.sourceRevision).inserted else {
                throw SeedError.invalidManifest
            }
            guideIDs.insert(row.guideID)
            if row.head == "ifAbsent", !initialHeads.insert(row.guideID).inserted {
                throw SeedError.invalidManifest
            }
            result.append(proposal)
        }
        guard guideIDs.count == manifest.logicalGuideCount,
              initialHeads == guideIDs else { throw SeedError.invalidManifest }
        return result
    }

    /// - Input: one stated manifest edition.
    /// - Output: immutable import proposal after exact seed-specific checks.
    /// - What: preserves declared author/license/source and cannot manufacture
    ///   compatibility, replace a selected head or execute the Markdown.
    /// - Dependencies: literal source receipt and shared byte validation.
    private static func validated(_ row: Edition) throws -> VersionedSkillImportEdition {
        let p = row.provenance
        let body = Data(row.content.markdownUTF8.utf8)
        let versionParts = row.versionLabel.split(separator: ".", omittingEmptySubsequences: false)
        guard row.guideID.hasPrefix("manual-"), row.guideID.utf8.count > 7,
              row.guideID.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
              !versionParts.isEmpty,
              versionParts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              row.sourceOrigin == sourceOrigin,
              row.sourceLocator == sourcePath + "#manualReferences[id=" + row.guideID + "]",
              row.sourceRevision == "sha256:" + p.canonicalRecordSHA256,
              Identity.validDigest(p.canonicalRecordSHA256),
              validGitSHA(p.catalogCommit), validGitSHA(p.catalogBlob), validGitSHA(p.licenseBlob),
              p.licensePath == "LICENSE", row.licenseID == "MIT",
              Identity.validDigest(p.licenseSHA256),
              Identity.digest(Data(row.licenseNotice.utf8)) == p.licenseSHA256,
              Identity.validIdentifier(p.declaredEditedAt), Identity.validIdentifier(p.originalSource, maxBytes: 2_048),
              p.compatibilityEvidence == nil,
              row.content.kind == "reviewedBody",
              Identity.validDigest(row.content.expectedSHA256), Identity.validBody(body),
              Identity.digest(body) == row.content.expectedSHA256 else {
            throw SeedError.invalidManifest
        }
        let head: VersionedSkillImportHead
        switch row.head {
        case "keep": head = .keep
        case "ifAbsent": head = .ifAbsentOnInsert
        default: throw SeedError.invalidManifest
        }
        let proposal = VersionedSkillImportEdition(
            guideID: row.guideID, versionLabel: row.versionLabel, sourceOrigin: row.sourceOrigin,
            sourceLocator: row.sourceLocator, sourceRevision: row.sourceRevision,
            licenseID: row.licenseID, licenseNotice: row.licenseNotice,
            authorDeclared: row.authorDeclared, name: row.name, summary: row.summary, category: row.category,
            tags: row.tags, stack: row.stack, declaredRequirements: row.declaredRequirements,
            content: .reviewedBody(markdownUTF8: body, expectedSHA256: row.content.expectedSHA256),
            head: head)
        guard ValidatedSkillImportEdition(proposal) != nil else { throw SeedError.invalidManifest }
        return proposal
    }

    /// - Input: a Git object ID preserved in the manifest.
    /// - Output: true for an exact lowercase SHA-1 label.
    /// - What: validates syntax, not ownership or a remote repository.
    /// - Dependencies: ASCII bytes.
    private static func validGitSHA(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
