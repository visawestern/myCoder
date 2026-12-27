import MyCoderCore

/// Only the already opened manual card exposes sections. Formatting neither
/// observes a fixture nor upgrades declared compatibility.
package enum SkillCatalogManualGuideSectionsDisplay {
    /// - Input: bounded authored sections and the current display language.
    /// - Output: ordered read-only metadata lines, or honest missing/invalid data.
    /// - What: keeps expected example behavior apart from any recorded observation.
    /// - Dependencies: SkillCatalogManualGuideSectionLabels and projected sections.
    package static func lines(_ sections: SkillCatalogManualGuideSections, language: AppLanguage) -> [String] {
        let labels = SkillCatalogManualGuideSectionLabels.localized(language)
        switch sections {
        case .unrecorded:
            return [labels.limitations + ": " + AppLocalization.string(.locSkillCatalogNotRecorded, language: language),
                    labels.observationUnrecorded]
        case .unavailable:
            return [labels.sectionsUnavailable]
        case .recorded(let guide):
            var lines = [list(labels.limitations, guide.limitations), list(labels.checks, guide.qualityChecks),
                         labels.example + ": " + guide.example]
            if let observed = guide.fixtureObservation {
                lines.append(labels.observation + ": " + observed.recordedAt
                             + "\n" + observed.source + "\n" + observed.outcome)
            } else {
                lines.append(labels.observationUnrecorded)
            }
            return lines
        }
    }

    /// - Input: localized heading and ordered authored labels from one edition.
    /// - Output: a single wrapping descriptive text block.
    /// - What: preserves literal content and authored order.
    /// - Dependencies: Swift Array.joined.
    private static func list(_ heading: String, _ values: [String]) -> String {
        heading + ":\n• " + values.joined(separator: "\n• ")
    }
}
