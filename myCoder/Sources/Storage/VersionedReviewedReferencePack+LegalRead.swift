import Foundation

extension VersionedReviewedReferencePack {
    /// - Input: one explicitly selected locally validated stored edition and bundle.
    /// - Output: complete exact associated legal texts, or refusal when unavailable.
    /// - What: matches the pinned reviewed manifest row by immutable edition,
    ///   source revision, body and notice bytes; never interprets a path/URL.
    /// - Dependencies: approved pack and legal resource receipts, bounded reads.
    package static func bundledLegalArtifacts(for selected: VersionedSkillEditionBody,
                                              bundle: Bundle = AgentResourceCatalog.catalogBundle)
        throws -> [VersionedReviewedLegalArtifacts.Receipt] {
        guard selected.edition.licenseID == "Apache-2.0" else { return [] }
        var result: [VersionedReviewedLegalArtifacts.Receipt]?
        let source = selected.edition.sourceOrigin
        let matchingIDs = Set(VersionedReviewedLegalArtifacts.approvedDescriptors.filter {
            ("github:" + $0.sourceRepo).utf8.elementsEqual(source.utf8)
        }.map(\.id))
        for pack in approvedDescriptors where !pack.requiredLegalArtifactIDs.isDisjoint(with: matchingIDs) {
            if Task.isCancelled { throw CancellationError() }
            let manifest = try approvedManifest(bundledData(packID: pack.id, bundle: bundle), pack: pack)
            let matches = manifest.editions.filter { matchesSelectedLegalEdition($0, selected) }
            guard matches.count <= 1 else { throw PackError.invalidManifest }
            if let row = matches.first {
                guard result == nil else { throw PackError.invalidManifest }
                _ = try validated(row, pack: pack)
                try validateLegalBindings(manifest, pack: pack, bundle: bundle)
                let references = try legalReferences(row, pack: pack)
                guard !references.isEmpty else { throw PackError.invalidManifest }
                result = try references.map { try VersionedReviewedLegalArtifacts.read($0, bundle: bundle) }
            }
        }
        guard let result else { throw PackError.invalidManifest }
        return result
    }

    /// - Input: an approved row and exact stored edition receipt.
    /// - Output: true only for the same immutable guide, body and legal declaration.
    /// - What: no current-head substitution, fallback or license guessing.
    /// - Dependencies: byte-exact identity and already validated DB receipt.
    static func matchesSelectedLegalEdition(_ row: Edition, _ selected: VersionedSkillEditionBody) -> Bool {
        let summary = selected.edition
        guard let notice = selected.licenseNotice else { return false }
        return row.guideID.utf8.elementsEqual(summary.guideID.utf8)
            && row.versionLabel.utf8.elementsEqual(summary.versionLabel.utf8)
            && row.sourceOrigin.utf8.elementsEqual(summary.sourceOrigin.utf8)
            && row.sourceLocator.utf8.elementsEqual(summary.sourceLocator.utf8)
            && row.sourceRevision.utf8.elementsEqual(summary.sourceRevision.utf8)
            && row.licenseID == summary.licenseID
            && row.content.expectedSHA256 == selected.bodySHA256
            && row.content.expectedSHA256 == summary.bodySHA256
            && row.content.markdownUTF8.utf8.elementsEqual(selected.markdown.utf8)
            && row.licenseNotice.utf8.elementsEqual(notice.utf8)
    }

}
