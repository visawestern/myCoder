import Foundation

/// Exact reviewed *own* editorial note seed. Separate from imported guide
/// summaries/bodies, verification, request selection and execution. Only the
/// explicit reviewed-library provisioning path may present these proposals.
package enum VersionedManualSkillReferenceSeed {
    package enum SeedError: Error, Equatable {
        case missingResource
        case oversizedManifest
        case invalidManifest
    }

    private static let resource = "versioned_manual_skill_reference_seed"
    private static let sourcePath = "myCoder/Sources/Storage/Resources/Catalog/versioned_manual_skill_reference_seed.json"
    private static let maxSeedBytes = 65_536
    private static let reviewedManifestSHA256 = "eb4ae2d3067dbac524a95e14f7ec5b54d75e64fc451b8ff7396e20128e0a4f96"
    private static let reviewedSourceManifestSHA256 = "5294696e47c2ea561f7a1f59acb79947e7e660e0eac5a73cc050c9cdf5fe0a0e"
    private typealias Identity = VersionedSkillCatalogIdentity

    private struct Manifest: Decodable {
        let format: String
        let sourceManifestSHA256: String
        let logicalGuideCount: Int
        let editionCount: Int
        let notes: [Note]
    }

    private struct Target: Decodable {
        let guideID: String
        let versionLabel: String
        let sourceOrigin: String
        let sourceLocator: String
        let sourceRevision: String
        let bodySHA256: String
    }

    private struct Note: Decodable {
        let target: Target
        let editorialID: String
        let editorialSource: String
        let reviewerDeclared: String
        let reviewedAt: Double
        let text: String
        let noteSHA256: String
        let head: String
        let runtimeVerification: String?
    }

    /// - Input: the fixed bundled Storage resources.
    /// - Output: the separate bounded note-manifest bytes.
    /// - What: reads only the one locally reviewed resource; no import.
    /// - Dependencies: Bundle, Data and explicit file size.
    package static func bundledData(bundle: Bundle = AgentResourceCatalog.catalogBundle) throws -> Data {
        guard let url = bundle.url(forResource: resource, withExtension: "json")
                ?? bundle.url(forResource: resource, withExtension: "json", subdirectory: "Catalog") else {
            throw SeedError.missingResource
        }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard let size, (1...maxSeedBytes).contains(size) else { throw SeedError.oversizedManifest }
        let data = try Data(contentsOf: url)
        guard (1...maxSeedBytes).contains(data.count) else { throw SeedError.oversizedManifest }
        return data
    }

    /// - Input: the application's fixed local note and own-edition seed resources.
    /// - Output: completely validated immutable editorial proposals.
    /// - What: no database read/write, source retrieval or compatibility inference.
    /// - Dependencies: both independently pinned reviewed seed manifests.
    package static func bundledNotes(bundle: Bundle = AgentResourceCatalog.catalogBundle)
        throws -> [VersionedSkillReferenceNoteInput] {
        try decode(bundledData(bundle: bundle), sourceSeed: VersionedManualSkillSeed.bundledData(bundle: bundle))
    }

    /// - Input: exact note manifest and exact previously reviewed own-edition manifest.
    /// - Output: nine separate note proposals for all eight own logical guides.
    /// - What: rejects changed note, provenance or source bytes even when self-consistent;
    ///   verifies full exact edition coverage and never assigns runtime evidence.
    /// - Dependencies: SHA-256, own manual seed decoder and shared note validation.
    package static func decode(_ data: Data, sourceSeed: Data) throws -> [VersionedSkillReferenceNoteInput] {
        guard (1...maxSeedBytes).contains(data.count) else { throw SeedError.oversizedManifest }
        guard Identity.digest(data).utf8.elementsEqual(reviewedManifestSHA256.utf8),
              Identity.digest(sourceSeed).utf8.elementsEqual(reviewedSourceManifestSHA256.utf8)
        else { throw SeedError.invalidManifest }
        let manifest: Manifest
        let editions: [VersionedSkillImportEdition]
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: data)
            editions = try VersionedManualSkillSeed.decode(sourceSeed)
        } catch { throw SeedError.invalidManifest }
        guard manifest.format == "mycoder-reviewed-own-reference-note-seed-v1",
              manifest.sourceManifestSHA256.utf8.elementsEqual(reviewedSourceManifestSHA256.utf8),
              manifest.notes.count == 9, manifest.editionCount == editions.count,
              manifest.editionCount == manifest.notes.count, manifest.logicalGuideCount == 8 else {
            throw SeedError.invalidManifest
        }
        var enumerated = Set<Int>()
        var guideIDs = Set<Data>()
        var editorialIDs = Set<UUID>()
        var proposals: [VersionedSkillReferenceNoteInput] = []
        for row in manifest.notes {
            let matching = editions.indices.filter { matches(row.target, edition: editions[$0]) }
            guard matching.count == 1, let index = matching.first, enumerated.insert(index).inserted,
                  let editorialID = UUID(uuidString: row.editorialID),
                  editorialID.uuidString.utf8.elementsEqual(row.editorialID.utf8),
                  editorialIDs.insert(editorialID).inserted else { throw SeedError.invalidManifest }
            let proposal = try validated(row, editorialID: editorialID)
            guideIDs.insert(Data(row.target.guideID.utf8))
            proposals.append(proposal)
        }
        guard enumerated.count == editions.count, guideIDs.count == manifest.logicalGuideCount else {
            throw SeedError.invalidManifest
        }
        return proposals
    }

    /// - Input: a manifest note target and an actual reviewed own edition.
    /// - Output: exact full source/version/body-digest equivalence.
    /// - What: no implicit approval of another version or source.
    /// - Dependencies: byte-exact metadata and already validated source seed.
    private static func matches(_ target: Target, edition: VersionedSkillImportEdition) -> Bool {
        guard case .reviewedBody(_, let digest) = edition.content else { return false }
        return target.guideID.utf8.elementsEqual(edition.guideID.utf8)
            && target.versionLabel.utf8.elementsEqual(edition.versionLabel.utf8)
            && target.sourceOrigin.utf8.elementsEqual(edition.sourceOrigin.utf8)
            && target.sourceLocator.utf8.elementsEqual(edition.sourceLocator.utf8)
            && target.sourceRevision.utf8.elementsEqual(edition.sourceRevision.utf8)
            && target.bodySHA256.utf8.elementsEqual(digest.utf8)
    }

    /// - Input: one exact approved own note row with canonical editorial identity.
    /// - Output: separate immutable note proposal, or a bounded error.
    /// - What: does not authorize raw guide instructions or certify compatibility;
    ///   permits initial reference-head selection only on genuinely new insertion.
    /// - Dependencies: pinned manifest, exact owner fields and validated note bytes.
    private static func validated(_ row: Note, editorialID: UUID) throws -> VersionedSkillReferenceNoteInput {
        let target = row.target
        guard row.head == "ifAbsent", row.runtimeVerification == nil,
              row.editorialSource.utf8.elementsEqual((sourcePath + "#editorialID=" + editorialID.uuidString).utf8),
              row.reviewerDeclared.utf8.elementsEqual("OpenAI Dot (editorial review)".utf8),
              row.reviewedAt == 1_798_393_260,
              Identity.validDigest(row.noteSHA256),
              Identity.digest(Data(row.text.utf8)).utf8.elementsEqual(row.noteSHA256.utf8)
        else { throw SeedError.invalidManifest }
        let proposal = VersionedSkillReferenceNoteInput(
            target: .init(guideID: target.guideID, versionLabel: target.versionLabel, sourceOrigin: target.sourceOrigin,
                          sourceLocator: target.sourceLocator, sourceRevision: target.sourceRevision,
                          bodySHA256: target.bodySHA256),
            editorialID: editorialID, editorialSource: row.editorialSource, reviewerDeclared: row.reviewerDeclared,
            reviewedAt: Date(timeIntervalSince1970: row.reviewedAt), text: row.text,
            noteSHA256: row.noteSHA256, head: .ifAbsent)
        guard proposal.isValid else { throw SeedError.invalidManifest }
        return proposal
    }

    /// - Input: the already explicitly provisioned editions and expected prepared
    ///   generation and catalog revision.
    /// - Output: committed exact separate note receipts, or no partial note change.
    /// - What: validates both bundled seeds before the existing atomic note import.
    ///   Never creates missing editions, replaces an existing head or invokes a skill.
    /// - Dependencies: local decoder and existing generation/revision-bound note store.
    package static func importBundledNotes(database: DatabaseManager,
        expectedGeneration: DatabaseStartupReadReceipt, expectedCatalogRevision: Int64)
        throws -> VersionedSkillReferenceBatchReceipt {
        guard database.startupReadReceipt == expectedGeneration else {
            throw VersionedSkillReferenceError.staleGeneration
        }
        return try database.importReviewedOwnSkillReferenceNotes(bundledNotes(),
            expectedGeneration: expectedGeneration, expectedCatalogRevision: expectedCatalogRevision)
    }
}
