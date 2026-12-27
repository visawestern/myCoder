import Foundation

/// Authored descriptive fields for one manual edition. No source is fetched,
/// no test is run and no compatibility is inferred while reading a card.
package enum SkillCatalogManualGuideSectionsDeclaration: Decodable, Equatable {
    case unavailable
    case recorded(Record)

    package struct Record: Decodable, Equatable {
        package let limitations: [String]
        package let qualityChecks: [String]
        package let example: String
        package let fixtureObservation: FixtureObservation?
        package let stackSupport: SkillCatalogStackDeclaration?
    }

    package struct FixtureObservation: Decodable, Equatable {
        package let recordedAt: String
        package let source: String
        package let outcome: String
    }

    /// - Input: optional authored sections of one local manual guide.
    /// - Output: literal record or unavailable fields, without throwing out the guide.
    /// - What: malformed supplemental data cannot erase unaffected editions.
    /// - Dependencies: Decodable and the isolated fixture observation schema.
    package init(from decoder: Decoder) {
        do {
            self = .recorded(try Record(from: decoder))
        } catch {
            self = .unavailable
        }
    }
}

package enum SkillCatalogManualGuideSections: Equatable {
    case unrecorded
    case unavailable
    case recorded(SkillCatalogManualGuideSectionsDeclaration.Record)

    /// - Input: one edition's optional literal sections.
    /// - Output: bounded sections or an explicitly absent/invalid marker.
    /// - What: records prepared examples apart from dated, scoped observations.
    /// - Dependencies: bounded label and Gregorian date validation.
    init(_ declaration: SkillCatalogManualGuideSectionsDeclaration?) {
        guard let declaration else {
            self = .unrecorded
            return
        }
        guard case .recorded(let record) = declaration,
              Self.labels(record.limitations), Self.labels(record.qualityChecks),
              Self.label(record.example, limit: 2_048),
              record.fixtureObservation.map(Self.validObservation) ?? true else {
            self = .unavailable
            return
        }
        self = .recorded(record)
    }

    /// - Input: a list of literal limitations or quality checks.
    /// - Output: true only if nonempty and within the fixed display bounds.
    /// - What: checks each label without normalizing its authored contents.
    /// - Dependencies: bounded label validation.
    private static func labels(_ values: [String]) -> Bool {
        (1...8).contains(values.count) && values.allSatisfy { label($0, limit: 384) }
    }

    /// - Input: one authored text value and its byte limit.
    /// - Output: true if nonblank, bounded, and free of control characters.
    /// - What: protects the read-only metadata display from malformed prose.
    /// - Dependencies: Foundation whitespace and control character sets.
    static func label(_ value: String, limit: Int) -> Bool {
        value.utf8.prefix(limit + 1).count <= limit
            && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    }

    /// - Input: one optional declared record of a fixture observation.
    /// - Output: true only for a dated, bounded literal source and outcome.
    /// - What: validates shape, not whether the observation proves compatibility.
    /// - Dependencies: Gregorian date and bounded label validation.
    static func validObservation(_ value: SkillCatalogManualGuideSectionsDeclaration.FixtureObservation) -> Bool {
        isCalendarDate(value.recordedAt) && label(value.source, limit: 512) && label(value.outcome, limit: 1_024)
    }

    /// - Input: a declared ISO calendar day with no time or locale information.
    /// - Output: true for the exact ASCII YYYY-MM-DD form and a real Gregorian day.
    /// - What: avoids displaying an impossible day as recorded evidence.
    /// - Dependencies: ASCII decimal digits and Gregorian month lengths.
    static func isCalendarDate(_ value: String) -> Bool {
        guard value.utf8.prefix(11).count == 10,
              value.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }) else { return false }
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map({ $0.utf8.count }) == [4, 2, 2],
              let year = Int(parts[0]), year > 0,
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), day > 0 else { return false }
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let monthLengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return day <= monthLengths[month - 1]
    }
}
