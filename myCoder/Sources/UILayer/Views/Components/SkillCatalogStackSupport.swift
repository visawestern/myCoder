import Foundation
import MyCoderCore

/// The range is a declaration. Only a separate, dated observation of the same edition
/// can supply a supported or obsolete status. A fixture example has no such authority.
package enum SkillCatalogStackDeclaration: Decodable, Equatable {
    case unavailable
    case recorded(Record)

    package struct Record: Decodable, Equatable {
        let range: String
        let evidence: Evidence?
    }

    package struct Evidence: Decodable, Equatable {
        package let guideID: String
        package let version: String
        package let range: String
        package let decision: Decision
        package let observation: SkillCatalogManualGuideSectionsDeclaration.FixtureObservation
    }

    package enum Decision: String, Decodable { case verified, obsolete }

    /// - Input: the optional declaration nested in a specific guide's sections.
    /// - Output: supplied record or unavailable state.
    /// - What: an invalid claim cannot remove the guide or claim compatibility.
    /// - Dependencies: Decodable and the typed evidence schema.
    package init(from decoder: Decoder) {
        do {
            self = .recorded(try Record(from: decoder))
        } catch {
            self = .unavailable
        }
    }
}

package struct SkillCatalogStackSupport: Equatable {
    package let range: String?
    package let evidence: SkillCatalogStackDeclaration.Evidence?

    /// - Input: exact edition identity, date and its own supplied stack record.
    /// - Output: range when declared, with evidence only for an exact, non-stale scope.
    /// - What: rejects claims transferred from another release, technology or earlier edit.
    /// - Dependencies: printable bounded labels, Gregorian date and UTF-8 identity.
    init(guideID: String, version: String, editedAt: String?, sections: SkillCatalogManualGuideSections) {
        guard case .recorded(let fields) = sections,
              case .recorded(let support) = fields.stackSupport,
              SkillCatalogManualGuideSections.label(support.range, limit: 256) else {
            range = nil
            evidence = nil
            return
        }
        range = support.range
        guard let claim = support.evidence,
              claim.guideID.utf8.elementsEqual(guideID.utf8), claim.version.utf8.elementsEqual(version.utf8),
              claim.range.utf8.elementsEqual(support.range.utf8),
              let editedAt, SkillCatalogManualGuideSections.isCalendarDate(editedAt),
              SkillCatalogManualGuideSections.validObservation(claim.observation),
              claim.observation.recordedAt >= editedAt else {
            evidence = nil
            return
        }
        evidence = claim
    }

    /// - Input: explicit language for a passive detail or edition comparison.
    /// - Output: separately labelled range and any observation of that exact edition.
    /// - What: no positive badge is inferred from skill dependencies or fixture dates.
    /// - Dependencies: SkillCatalogEvidenceLabels and the supplied stack evidence.
    package func lines(language: AppLanguage) -> [String] {
        let labels = SkillCatalogEvidenceLabels.localized(language)
        let first = labels.range + ": " + (range ?? AppLocalization.string(.locSkillCatalogNotRecorded, language: language))
        guard let evidence else { return [first, labels.unknown] }
        let status = evidence.decision == .verified ? labels.verified : labels.obsolete
        let observation = evidence.observation
        return [first, status + " · " + observation.recordedAt, observation.source, observation.outcome]
    }
}
