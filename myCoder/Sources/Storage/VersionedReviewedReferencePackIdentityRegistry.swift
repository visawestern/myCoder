import Foundation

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
