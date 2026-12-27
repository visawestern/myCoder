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
        // Internal approval receipt fields; callers can only request a compiled pack ID.
        let manifestSHA256: String
        let allowedLicenses: Set<String>
        let requiredLegalArtifactIDs: Set<String>

        /// - Input: compiled exact pack identity, allowed rights and optional legal resource receipts.
        /// - Output: internal fixed descriptor; callers cannot register new packs.
        /// - What: ordinary complete notices keep the empty resource set.
        /// - Dependencies: fixed compiled descriptor source.
        init(id: String, resourceName: String, editionCount: Int, logicalGuideCount: Int,
             manifestSHA256: String, allowedLicenses: Set<String>, requiredLegalArtifactIDs: Set<String> = []) {
            self.id = id
            self.resourceName = resourceName
            self.editionCount = editionCount
            self.logicalGuideCount = logicalGuideCount
            self.manifestSHA256 = manifestSHA256
            self.allowedLicenses = allowedLicenses
            self.requiredLegalArtifactIDs = requiredLegalArtifactIDs
        }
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
    package static let approvedDescriptors: [Descriptor] = VersionedReviewedReferencePackApprovedDescriptors.entries

    private static let maxManifestBytes = 8_388_608
    private static let maxEditionsPerPack = 128
    private static let maxCatalogEditions = 32_768
    private typealias Identity = VersionedSkillCatalogIdentity

    struct Manifest: Decodable {
        let format: String
        let packID: String
        let approvalState: String
        let logicalGuideCount: Int
        let editionCount: Int
        let editions: [Edition]
    }

    struct Content: Decodable {
        let kind: String
        let markdownUTF8: String
        let expectedSHA256: String
    }

    struct Review: Decodable {
        let status: String
        let dateUTC: String
        let method: String
        let sourceCandidateManifestBlob: String
        let sourceCandidateManifestSHA256: String
        let sourceCandidateIndex: Int
    }

    struct Provenance: Decodable {
        let sourceRepo: String
        let commit: String
        let path: String
        let sourceAnchor: String?
        let sourceAnchorStartLine: Int?
        let sourceAnchorSectionSHA256: String?
        let sourceBlob: String
        let sourceSHA256: String
        let licensePath: String
        let licenseBlob: String
        let licenseSHA256: String
        let licenseNoticeSHA256: String?
        let licenseNoticeKind: String?
        let licenseEvidenceKind: String?
        let bundledLegalArtifacts: [VersionedReviewedLegalArtifacts.Reference]?
        let documentationLicenseReferencePath: String?
        let documentationLicenseReferenceBlob: String?
        let upstreamAuthorDeclared: String?
        let upstreamVersionDeclared: String?
        let localEditor: String
        let editorialReviewedDate: String
        let scope: String
        let runtimeVerification: String?
        let independentReview: Review
    }

    struct Edition: Decodable {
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
    package static func decode(_ data: Data, packID: String, bundle: Bundle = AgentResourceCatalog.catalogBundle)
        throws -> [VersionedSkillImportEdition] {
        let pack = try descriptor(packID)
        let manifest = try approvedManifest(data, pack: pack)
        try validateLegalBindings(manifest, pack: pack, bundle: bundle)
        let editions = try manifest.editions.map { try validated($0, pack: pack) }
        guard Set(editions.map { Data($0.guideID.utf8) }).count == manifest.logicalGuideCount else {
            throw PackError.invalidManifest
        }
        return editions
    }

    /// - Input: fixed pack descriptor and its literal bytes.
    /// - Output: exact digest-pinned, structurally bounded manifest.
    /// - What: never accepts another pack, a changed hash or unapproved content.
    /// - Dependencies: fixed receipt and JSON decoder.
    static func approvedManifest(_ data: Data, pack: Descriptor) throws -> Manifest {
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
        return manifest
    }

    /// - Input: approved manifest, its fixed allowed legal artifact IDs and bundle.
    /// - Output: no value unless each exact edition's required complete text exists.
    /// - What: validates row-source/rights associations, then all fixed legal bytes
    ///   before import; an unreferenced, missing or swapped artifact cannot pass.
    /// - Dependencies: immutable legal descriptor receipts and exact row identities.
    static func validateLegalBindings(_ manifest: Manifest, pack: Descriptor, bundle: Bundle) throws {
        var used = Set<String>()
        for row in manifest.editions {
            let references = try legalReferences(row, pack: pack)
            used.formUnion(references.map(\.id))
        }
        guard used == pack.requiredLegalArtifactIDs else { throw PackError.invalidManifest }
        try VersionedReviewedLegalArtifacts.preflight(pack.requiredLegalArtifactIDs, bundle: bundle)
    }

    /// - Input: one exact row and its compiled pack descriptor.
    /// - Output: validated complete license/NOTICE pointers, or refusal.
    /// - What: ordinary bounded notices have no separate resource; Apache-2.0
    ///   requires the exact reviewed artifact set and stored attribution receipt.
    /// - Dependencies: source identity, raw legal hashes and fixed legal descriptors.
    static func legalReferences(_ row: Edition, pack: Descriptor) throws -> [VersionedReviewedLegalArtifacts.Reference] {
        let p = row.provenance
        let rights = VersionedReviewedLegalArtifacts.EditionRights(
            licenseID: row.licenseID, sourceRepo: p.sourceRepo, sourceCommit: p.commit,
            licensePath: p.licensePath, licenseBlob: p.licenseBlob,
            licenseSHA256: p.licenseSHA256, storedNotice: row.licenseNotice)
        return try VersionedReviewedLegalArtifacts.references(for: rights,
            declared: p.bundledLegalArtifacts ?? [], allowedArtifactIDs: pack.requiredLegalArtifactIDs)
    }

    /// - Input: one fixed reviewed pack ID, not a path or URL.
    /// - Output: immutable import proposals; no data is written.
    /// - What: revalidates the exact approved resource on each read.
    /// - Dependencies: bounded local read and digest-pinned decoder.
    package static func bundledEditions(packID: String, bundle: Bundle = AgentResourceCatalog.catalogBundle)
        throws -> [VersionedSkillImportEdition] {
        try decode(bundledData(packID: packID, bundle: bundle), packID: packID, bundle: bundle)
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
    static func validated(_ row: Edition, pack: Descriptor) throws -> VersionedSkillImportEdition {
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
              [p.commit, p.path].allSatisfy({ row.content.markdownUTF8.contains($0) }),
              p.sourceAnchor.map({ row.content.markdownUTF8.contains($0) }) ?? true else {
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
            && validSourceLocator(row)
            && row.sourceRevision.utf8.elementsEqual(sourceRevision.utf8)
            && validGitSHA(p.commit) && validGitSHA(p.sourceBlob) && validGitSHA(p.licenseBlob)
            && Identity.validDigest(p.sourceSHA256) && Identity.validDigest(p.licenseSHA256)
            && pack.allowedLicenses.contains(row.licenseID)
            && validLicenseEvidence(p)
            && validDocumentationLicenseReference(p)
            && validStoredLicenseNotice(row)
            && Identity.validIdentifier(p.localEditor) && row.authorDeclared.utf8.elementsEqual(p.localEditor.utf8)
            && (p.upstreamAuthorDeclared.map { Identity.validText($0, maxBytes: 1_024) } ?? true)
            && (p.upstreamVersionDeclared.map { Identity.validIdentifier($0) } ?? true)
            && Identity.validIdentifier(p.editorialReviewedDate)
            && Identity.validText(p.scope, maxBytes: 4_096)
            && p.runtimeVerification == nil && validReview(p.independentReview)
    }



    /// - Input: a pinned source path and optional exact documented section receipt.
    /// - Output: whether the stored locator precisely reflects that path and anchor.
    /// - What: requires a bounded literal anchor, positive source line and section
    ///   SHA-256 together; it never resolves links, guesses sections or fetches files.
    /// - Dependencies: shared digest validation and exact UTF-8 identity.
    private static func validSourceLocator(_ row: Edition) -> Bool {
        let p = row.provenance
        guard !p.path.contains("#"), !p.path.contains("?") else { return false }
        guard let anchor = p.sourceAnchor else {
            return p.sourceAnchorStartLine == nil && p.sourceAnchorSectionSHA256 == nil
                && row.sourceLocator.utf8.elementsEqual(p.path.utf8)
        }
        guard (1...256).contains(anchor.utf8.count),
              anchor.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                                           || (97...122).contains($0) || [45, 46, 95].contains($0) }),
              anchor.utf8.contains(where: { (48...57).contains($0) || (65...90).contains($0)
                                           || (97...122).contains($0) }),
              let line = p.sourceAnchorStartLine, (1...10_000_000).contains(line),
              let digest = p.sourceAnchorSectionSHA256, Identity.validDigest(digest) else { return false }
        return row.sourceLocator.utf8.elementsEqual((p.path + "#" + anchor).utf8)
    }


    /// - Input: exact raw license evidence and its explicitly selected notice receipt.
    /// - Output: true for a reviewed evidence kind with consistent raw identity.
    /// - What: distinguishes policy declarations/explicit per-file headers from
    ///   a raw legal-code file; none of these labels certifies a new right.
    /// - Dependencies: pinned manifest and byte-exact source receipts.
    private static func validLicenseEvidence(_ provenance: Provenance) -> Bool {
        guard let kind = provenance.licenseEvidenceKind else { return true }
        guard provenance.licenseNoticeSHA256 != nil else { return false }
        switch kind {
        case "repository-policy-statement": return true
        case "per-file-spdx-header":
            return provenance.licensePath.utf8.elementsEqual(provenance.path.utf8)
                && provenance.licenseBlob == provenance.sourceBlob
                && provenance.licenseSHA256 == provenance.sourceSHA256
        default: return false
        }
    }

    /// - Input: optional source document establishing applicability of the raw license.
    /// - Output: true for a complete bounded reference pair, or when absent.
    /// - What: retains an explicit pinned rights reference without fetching it.
    /// - Dependencies: relative path and Git object syntax checks.
    private static func validDocumentationLicenseReference(_ provenance: Provenance) -> Bool {
        switch (provenance.documentationLicenseReferencePath, provenance.documentationLicenseReferenceBlob) {
        case (nil, nil): return true
        case (let path?, let blob?): return validRelativePath(path) && validGitSHA(blob)
        default: return false
        }
    }

    /// - Input: an exact manifest row with raw license and optional stored-notice receipts.
    /// - Output: whether the stored notice's bytes match their own approved digest.
    /// - What: preserves raw source license SHA separately; bounded attribution
    ///   notices or full notices with additional credit have explicit own digests.
    /// - Dependencies: pinned manifest, digest and plain-text identity validation.
    private static func validStoredLicenseNotice(_ row: Edition) -> Bool {
        let p = row.provenance
        let digest: String
        if let suppliedDigest = p.licenseNoticeSHA256 {
            guard let kind = p.licenseNoticeKind, Identity.validIdentifier(kind) else { return false }
            digest = suppliedDigest
        } else {
            guard p.licenseNoticeKind == nil else { return false }
            digest = p.licenseSHA256
        }
        return Identity.validDigest(digest)
            && Identity.digest(Data(row.licenseNotice.utf8)).utf8.elementsEqual(digest.utf8)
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

