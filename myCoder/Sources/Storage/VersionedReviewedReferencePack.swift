import Foundation

/// Fixed, independently reviewed reference packs shipped with the package.
/// The descriptor list is the approval boundary: caller-supplied hashes,
/// files, URLs and staged candidate manifests cannot approve new content.
/// Decoding and preflight do not import, install, select or execute anything.
package enum VersionedReviewedReferencePack {
    package struct Descriptor: Equatable, Sendable {
        package let id: String
        package let resourceName: String
        package let editionCount: Int
        package let logicalGuideCount: Int
        fileprivate let manifestSHA256: String
        fileprivate let allowedLicenses: Set<String>
    }

    package struct Inventory: Sendable {
        package let descriptors: [Descriptor]
        package let editionCount: Int
        package let logicalGuideCount: Int
    }

    package enum PackError: Error, Equatable {
        case unknownPack
        case missingResource
        case oversizedManifest
        case invalidManifest
        case overlappingCatalogIdentity
        case invalidInitialHead
    }

    // Only add exact bytes after separate source, rights and editorial review.
    // Keep the original locally authored manual seed's approval independent.
    package static let approvedDescriptors: [Descriptor] = [
        Descriptor(id: "reviewed-reference-pack-001",
                   resourceName: "versioned_reviewed_reference_pack_001",
                   editionCount: 7, logicalGuideCount: 7,
                   manifestSHA256: "00fa2cd8e58fa09725637b3e9ea9af381006452fb389459e2a3540c43549ac6d",
                   allowedLicenses: ["MIT", "BSD-3-Clause"]),
        Descriptor(id: "reviewed-reference-pack-002",
                   resourceName: "versioned_reviewed_reference_pack_002",
                   editionCount: 32, logicalGuideCount: 32,
                   manifestSHA256: "8fc4f9793f694037d37b58c9e23498dce5ec676d24b0b555eda99de15ea07de3",
                   allowedLicenses: ["MIT"]),
        Descriptor(id: "reviewed-reference-pack-003",
                   resourceName: "versioned_reviewed_reference_pack_003",
                   editionCount: 45, logicalGuideCount: 45,
                   manifestSHA256: "c434ff1ddabd89f71b33bafd76dd51300acf79152ff7bce1ee760b8220dcf72e",
                   allowedLicenses: ["MIT"]),
        Descriptor(id: "reviewed-reference-pack-004",
                   resourceName: "versioned_reviewed_reference_pack_004",
                   editionCount: 17, logicalGuideCount: 17,
                   manifestSHA256: "c72a9222b2501e685c7fb93c6eb3d3b37091399a62a776d64f08aa0a58b3f58f",
                   allowedLicenses: ["MIT", "BSD-3-Clause"]),
        Descriptor(id: "reviewed-reference-pack-005",
                   resourceName: "versioned_reviewed_reference_pack_005",
                   editionCount: 14, logicalGuideCount: 14,
                   manifestSHA256: "6a2e426c81111a7997d0449ec97c1fcd64d36db0462b767a322be66085e3ef94",
                   allowedLicenses: ["MIT"]),
        Descriptor(id: "reviewed-reference-pack-006",
                   resourceName: "versioned_reviewed_reference_pack_006",
                   editionCount: 6, logicalGuideCount: 6,
                   manifestSHA256: "992db4c4690ea7e118940ab0b7c62bc36ce227cd9f0aeb0121ded3a5e63ab9ae",
                   allowedLicenses: ["MIT"]),
        Descriptor(id: "reviewed-reference-pack-007",
                   resourceName: "versioned_reviewed_reference_pack_007",
                   editionCount: 10, logicalGuideCount: 10,
                   manifestSHA256: "8ee06e51ff51e5df127b0e16bf21b53b8c861fb8edb7286463dfd2ab48fd613a",
                   allowedLicenses: ["MIT"])
    ]

    private static let maxManifestBytes = 8_388_608
    private static let maxEditionsPerPack = 128
    private static let maxCatalogEditions = 32_768
    private typealias Identity = VersionedSkillCatalogIdentity

    private struct Manifest: Decodable {
        let format: String
        let packID: String
        let approvalState: String
        let logicalGuideCount: Int
        let editionCount: Int
        let editions: [Edition]
    }

    private struct Content: Decodable {
        let kind: String
        let markdownUTF8: String
        let expectedSHA256: String
    }

    private struct Review: Decodable {
        let status: String
        let dateUTC: String
        let method: String
        let sourceCandidateManifestBlob: String
        let sourceCandidateManifestSHA256: String
        let sourceCandidateIndex: Int
    }

    private struct Provenance: Decodable {
        let sourceRepo: String
        let commit: String
        let path: String
        let sourceBlob: String
        let sourceSHA256: String
        let licensePath: String
        let licenseBlob: String
        let licenseSHA256: String
        let upstreamAuthorDeclared: String?
        let upstreamVersionDeclared: String?
        let localEditor: String
        let editorialReviewedDate: String
        let scope: String
        let runtimeVerification: String?
        let independentReview: Review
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
        let stack: [String]?
        let declaredRequirements: [String]?
        let content: Content
        let head: String
        let provenance: Provenance
    }

    /// - Input: one literal compiled pack ID and the application's Storage bundle.
    /// - Output: a bounded byte snapshot of that fixed resource.
    /// - What: never resolves a caller-provided path or remote source.
    /// - Dependencies: fixed descriptor, Bundle, FileHandle.
    package static func bundledData(packID: String, bundle: Bundle = AgentResourceCatalog.catalogBundle)
        throws -> Data {
        let pack = try descriptor(packID)
        guard let url = bundle.url(forResource: pack.resourceName, withExtension: "json")
                ?? bundle.url(forResource: pack.resourceName, withExtension: "json", subdirectory: "Catalog") else {
            throw PackError.missingResource
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size > 0, size <= maxManifestBytes else {
            throw PackError.oversizedManifest
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() } // best-effort: read-only handle close cannot change approved bytes
        guard let bytes = try handle.read(upToCount: maxManifestBytes + 1),
              !bytes.isEmpty, bytes.count <= maxManifestBytes else {
            throw PackError.oversizedManifest
        }
        return bytes
    }

    /// - Input: one fixed bundled pack ID and its exact approved bytes.
    /// - Output: reviewed data-only import proposals, in manifest order.
    /// - What: fails closed on any unapproved digest or invalid data.
    /// - Dependencies: immutable descriptor, decoder and import validation.
    package static func decode(_ data: Data, packID: String) throws -> [VersionedSkillImportEdition] {
        let pack = try descriptor(packID)
        guard !data.isEmpty, data.count <= maxManifestBytes else { throw PackError.oversizedManifest }
        guard Identity.digest(data) == pack.manifestSHA256 else { throw PackError.invalidManifest }
        let manifest: Manifest
        do { manifest = try JSONDecoder().decode(Manifest.self, from: data) }
        catch { throw PackError.invalidManifest }
        guard manifest.format == "mycoder-reviewed-reference-pack-v1",
              manifest.packID.utf8.elementsEqual(pack.id.utf8),
              manifest.approvalState == "independently-reviewed",
              manifest.editionCount == pack.editionCount, manifest.logicalGuideCount == pack.logicalGuideCount,
              (1...maxEditionsPerPack).contains(manifest.editions.count),
              manifest.editions.count == manifest.editionCount else { throw PackError.invalidManifest }
        let editions = try manifest.editions.map { try validated($0, pack: pack) }
        guard Set(editions.map { Data($0.guideID.utf8) }).count == manifest.logicalGuideCount else {
            throw PackError.invalidManifest
        }
        return editions
    }

    /// - Input: one fixed reviewed pack ID, not a path or URL.
    /// - Output: immutable import proposals; no data is written.
    /// - What: revalidates the exact approved resource on each read.
    /// - Dependencies: bounded local read and digest-pinned decoder.
    package static func bundledEditions(packID: String, bundle: Bundle = AgentResourceCatalog.catalogBundle)
        throws -> [VersionedSkillImportEdition] {
        try decode(bundledData(packID: packID, bundle: bundle), packID: packID)
    }

    /// - Input: the application's bundled manual seed and all compiled reviewed packs.
    /// - Output: the approved descriptors in insertion order, after exact identity checks.
    /// - What: validates across packs before any writes, retaining only identity/digest keys.
    ///   The provisioner may then import each bounded, revalidated pack separately.
    /// - Dependencies: original pinned seed and exact resource decoders.
    package static func preflight(bundle: Bundle = AgentResourceCatalog.catalogBundle) throws -> [Descriptor] {
        try preflightInventory(bundle: bundle).descriptors
    }

    /// - Input: the fixed bundled seed and every compiled reviewed pack.
    /// - Output: exact inventory counts (unique guide IDs, distinct editions),
    ///   not the sum of per-pack logical guide counts when versions overlap.
    /// - What: bounds all pack validation before import; counts validated
    ///   proposal identities, not actual database writes or runtime evidence.
    /// - Dependencies: fixed resources and cross-pack registry.
    package static func preflightInventory(bundle: Bundle = AgentResourceCatalog.catalogBundle) throws -> Inventory {
        var registry = VersionedReviewedReferencePackIdentityRegistry()
        let manual = try VersionedManualSkillSeed.bundledEditions(bundle: bundle)
        try registry.register(manual)
        var count = manual.count
        for pack in approvedDescriptors {
            count += pack.editionCount
            guard count <= maxCatalogEditions else { throw PackError.oversizedManifest }
            try registry.register(bundledEditions(packID: pack.id, bundle: bundle))
        }
        return Inventory(descriptors: approvedDescriptors, editionCount: registry.editionCount,
                         logicalGuideCount: registry.logicalGuideCount)
    }

    /// - Input: the caller's exact symbolic pack ID.
    /// - Output: its fixed reviewed descriptor or unknown-pack error.
    /// - What: accepts only a byte-exact compiled allowlist entry.
    /// - Dependencies: immutable approvedDescriptors list.
    private static func descriptor(_ id: String) throws -> Descriptor {
        guard let pack = approvedDescriptors.first(where: { $0.id.utf8.elementsEqual(id.utf8) }) else {
            throw PackError.unknownPack
        }
        return pack
    }

    /// - Input: a row from exact already approved manifest bytes.
    /// - Output: one inert edition preserving source/rights/editor distinction.
    /// - What: checks body and rights digest; original source receipt is explicit,
    ///   not fetched by the app, and runtime compatibility is not manufactured.
    /// - Dependencies: review receipt and shared import validation.
    private static func validated(_ row: Edition, pack: Descriptor) throws -> VersionedSkillImportEdition {
        let p = row.provenance
        let body = Data(row.content.markdownUTF8.utf8)
        guard row.content.kind == "reviewedBody",
              Identity.validBody(body), Identity.validDigest(row.content.expectedSHA256),
              Identity.digest(body) == row.content.expectedSHA256,
              validProvenance(row, pack: pack) else { throw PackError.invalidManifest }
        let head: VersionedSkillImportHead
        switch row.head {
        case "keep": head = .keep
        case "ifAbsentOnInsert": head = .ifAbsentOnInsert
        default: throw PackError.invalidInitialHead
        }
        let proposal = VersionedSkillImportEdition(
            guideID: row.guideID, versionLabel: row.versionLabel, sourceOrigin: row.sourceOrigin,
            sourceLocator: row.sourceLocator, sourceRevision: row.sourceRevision,
            licenseID: row.licenseID, licenseNotice: row.licenseNotice,
            authorDeclared: row.authorDeclared, name: row.name, summary: row.summary, category: row.category,
            tags: row.tags, stack: row.stack, declaredRequirements: row.declaredRequirements,
            content: .reviewedBody(markdownUTF8: body, expectedSHA256: row.content.expectedSHA256),
            head: head)
        guard ValidatedSkillImportEdition(proposal) != nil,
              [p.commit, p.path].allSatisfy({ row.content.markdownUTF8.contains($0) }) else {
            throw PackError.invalidManifest
        }
        return proposal
    }

    /// - Input: manifest edition and its fixed reviewed descriptor.
    /// - Output: whether the explicit source, rights, editor and review fields match.
    /// - What: validates saved receipts, without fetching or certifying upstream facts.
    /// - Dependencies: body digest, full license notice and shared identity validation.
    private static func validProvenance(_ row: Edition, pack: Descriptor) -> Bool {
        let p = row.provenance
        let sourceRevision = "git-blob:" + p.sourceBlob + ";editorial-body-sha256:" + row.content.expectedSHA256
        return p.sourceRepo.split(separator: "/", omittingEmptySubsequences: false).count == 2
            && validRelativePath(p.sourceRepo) && validRelativePath(p.path) && validRelativePath(p.licensePath)
            && row.sourceOrigin.utf8.elementsEqual(("github:" + p.sourceRepo).utf8)
            && row.sourceLocator.utf8.elementsEqual(p.path.utf8)
            && row.sourceRevision.utf8.elementsEqual(sourceRevision.utf8)
            && validGitSHA(p.commit) && validGitSHA(p.sourceBlob) && validGitSHA(p.licenseBlob)
            && Identity.validDigest(p.sourceSHA256) && Identity.validDigest(p.licenseSHA256)
            && pack.allowedLicenses.contains(row.licenseID)
            && Identity.digest(Data(row.licenseNotice.utf8)) == p.licenseSHA256
            && Identity.validIdentifier(p.localEditor) && row.authorDeclared.utf8.elementsEqual(p.localEditor.utf8)
            && (p.upstreamAuthorDeclared.map { Identity.validText($0, maxBytes: 1_024) } ?? true)
            && (p.upstreamVersionDeclared.map { Identity.validIdentifier($0) } ?? true)
            && Identity.validIdentifier(p.editorialReviewedDate)
            && Identity.validText(p.scope, maxBytes: 4_096)
            && p.runtimeVerification == nil && validReview(p.independentReview)
    }

    /// - Input: the explicitly recorded independent editorial review receipt.
    /// - Output: true only for a bounded accepted receipt with exact candidate identity.
    /// - What: checks recorded review structure, not runtime compatibility.
    /// - Dependencies: literal status, date, method and digest validation.
    private static func validReview(_ review: Review) -> Bool {
        review.status == "accepted" && Identity.validIdentifier(review.dateUTC)
            && Identity.validText(review.method, maxBytes: 4_096)
            && validGitSHA(review.sourceCandidateManifestBlob)
            && Identity.validDigest(review.sourceCandidateManifestSHA256)
            && review.sourceCandidateIndex > 0
    }

    /// - Input: inert repository-relative path or repository label.
    /// - Output: true for a bounded unambiguous relative path.
    /// - What: disallows empty, dot and parent components without resolving anything.
    /// - Dependencies: exact string validation and component splitting.
    private static func validRelativePath(_ value: String) -> Bool {
        Identity.validIdentifier(value, maxBytes: 2_048) && !value.contains("\\")
            && value.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// - Input: literal source or license Git object ID.
    /// - Output: true for exactly 40 lowercase ASCII hexadecimal bytes.
    /// - What: checks SHA-1 syntax; does not access any repository.
    /// - Dependencies: UTF-8 byte inspection.
    private static func validGitSHA(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// Cross-pack identity preflight. New guides have one seed-only preference
/// in their first atomic batch; later immutable versions may retain history
/// but never implicitly replace or restore a user's chosen/cleared head.
struct VersionedReviewedReferencePackIdentityRegistry {
    private var guides = Set<Data>()
    private var editionKeys = Set<Data>()
    private var sourceKeys = Set<Data>()
    private var bodyOwners: [String: Data] = [:]
    var editionCount: Int { editionKeys.count }
    var logicalGuideCount: Int { guides.count }

    /// - Input: one already validated, bounded atomic import group.
    /// - Output: retained exact identity keys or a collision/head error.
    /// - What: prevents duplicate editions/sources, cross-guide body aliases,
    ///   and later packs reactivating a historical guide's head.
    /// - Dependencies: shared import validator and exact byte-key sets.
    mutating func register(_ editions: [VersionedSkillImportEdition]) throws {
        typealias PackError = VersionedReviewedReferencePack.PackError
        var newGuides = Set<Data>()
        var initialHeads = Set<Data>()
        for edition in editions {
            guard ValidatedSkillImportEdition(edition) != nil else { throw PackError.invalidManifest }
            let guide = Data(edition.guideID.utf8)
            if guides.insert(guide).inserted { newGuides.insert(guide) }
            guard editionKeys.insert(key([edition.guideID, edition.versionLabel])).inserted,
                  sourceKeys.insert(key([edition.sourceOrigin, edition.sourceLocator, edition.sourceRevision])).inserted,
                  case .reviewedBody(_, let digest) = edition.content,
                  bodyOwners[digest].map({ $0 == guide }) ?? true else {
                throw PackError.overlappingCatalogIdentity
            }
            bodyOwners[digest] = guide
            switch edition.head {
            case .keep: break
            case .ifAbsentOnInsert:
                guard newGuides.contains(guide), initialHeads.insert(guide).inserted else {
                    throw PackError.invalidInitialHead
                }
            default: throw PackError.invalidInitialHead
            }
        }
        guard newGuides == initialHeads else { throw PackError.invalidInitialHead }
    }

    /// - Input: validated non-NUL identity components in fixed order.
    /// - Output: one byte-exact tuple key without Unicode normalization.
    /// - What: separates components unambiguously for duplicate detection.
    /// - Dependencies: shared identifier rule and UTF-8 Data.
    private func key(_ values: [String]) -> Data {
        // The shared importer rejects NUL in identity fields before this key.
        Data(values.joined(separator: "\u{0}").utf8)
    }
}
