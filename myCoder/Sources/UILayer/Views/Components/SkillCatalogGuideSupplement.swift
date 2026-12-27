import Foundation
import MyCoderStorage

/// Editorial annotations in the reference browser. The installation catalogue never decodes them.
package struct SkillCatalogGuideSupplement: Decodable, Equatable {
    package struct Origin: Decodable, Equatable {
        package let author: String
        package let revision: String
        package let editedAt: String
        package let source: String
        package let review: SkillCatalogManualGuideSectionsDeclaration.FixtureObservation
    }

    struct Entry: Decodable, Equatable {
        let id: String
        let version: String
        let source: String
        let stackTags: [String]
        let taskTags: [String]
        let guideSections: SkillCatalogManualGuideSectionsDeclaration
    }

    let origin: Origin
    let cards: [Entry]
}

struct SkillCatalogGuideIndex {
    private typealias Projection = SkillCatalogManualReferenceProjection
    private let origin: SkillCatalogGuideSupplement.Origin?
    private let records: [String: SkillCatalogGuideSupplement.Entry]

    /// - Input: a reference document's optional annotation series.
    /// - Output: valid shared attribution and at most one note for each unambiguous ID.
    /// - What: keeps supplemental documentation independent of installable identity and history.
    /// - Dependencies: bounded labels, literal identifiers and calendar-day validation.
    init(_ series: SkillCatalogGuideSupplement?) {
        guard let series, Self.valid(series.origin) else {
            origin = nil
            records = [:]
            return
        }
        origin = series.origin
        records = Dictionary(grouping: series.cards, by: \.id).compactMapValues { entries in
            entries.count == 1 ? entries.first : nil
        }
    }

    /// - Input: an exact entry already admitted by the browser.
    /// - Output: the matching edition's annotation, or none for missing or stale references.
    /// - What: prevents old notes from silently appearing on another source or release.
    /// - Dependencies: the passive catalogue's ID, version, declared source and tag checks.
    func guide(for skill: CatalogSkillItem) -> SkillCatalogManualReferenceMetadata? {
        guard let origin, let entry = records[skill.id], Projection.token(entry.id),
              Projection.token(entry.version, allowDot: true),
              let version = skill.version, entry.version.utf8.elementsEqual(version.utf8),
              let source = skill.sourceRepo, entry.source.utf8.elementsEqual(source.utf8),
              Projection.boundedLabel(source, limit: 512) != nil,
              Projection.validTags(entry.stackTags), Projection.validTags(entry.taskTags) else { return nil }
        return .init(guideID: entry.id, version: entry.version, stackTags: entry.stackTags, taskTags: entry.taskTags,
                     author: origin.author, editedAt: origin.editedAt,
                     guideSections: .init(entry.guideSections), supplement: origin)
    }

    /// - Input: editorial attribution for the attached guide series.
    /// - Output: true for complete, dated and bounded editorial information.
    /// - What: ensures documentation checks do not predate the reviewed edition.
    /// - Dependencies: Gregorian day checks and explicit documentation review.
    private static func valid(_ origin: SkillCatalogGuideSupplement.Origin) -> Bool {
        Projection.boundedLabel(origin.author, limit: 256) != nil
            && Projection.boundedLabel(origin.source, limit: 512) != nil
            && Projection.token(origin.revision, allowDot: true)
            && SkillCatalogManualGuideSections.isCalendarDate(origin.editedAt)
            && SkillCatalogManualGuideSections.validObservation(origin.review)
            && origin.review.recordedAt >= origin.editedAt
    }
}
