import Foundation
import MyCoderStorage

/// Literal, manually supplied reference metadata only. This is not an
/// installable skill, an executable definition or a checked dependency.
package struct SkillCatalogReferenceRevisionRecord: Decodable, Equatable {
    package let skillID: String
    package let version: String
    package let name: String
    package let description: String
    package let category: String?
    package let sourceRepo: String?
    package let dependencies: [String]?
    package let author: String?
    package let editedAt: String?
    package let verifiedAt: String?
}

package enum SkillCatalogReferenceHistoryInput: Equatable {
    case unrecorded
    case unavailable
    case recorded([SkillCatalogReferenceRevisionRecord])
}

/// A newly authored, read-only manual guide edition, never a CatalogSkillItem.
/// No install path, executable body, tool or provider selection exists here.
package struct SkillCatalogManualReferenceRecord: Decodable, Equatable {
    package let id: String
    package let version: String
    package let name: String
    package let description: String
    package let category: String
    package let stackTags: [String]
    package let taskTags: [String]
    package let source: String?
    package let requirements: [String]?
    package let author: String?
    package let editedAt: String?
    package let guideSections: SkillCatalogManualGuideSectionsDeclaration?
}

package enum SkillCatalogManualReferencesInput: Equatable {
    case unrecorded
    case unavailable
    case recorded([SkillCatalogManualReferenceRecord])
}

/// Decode optional manually authored references and declared history from the very same owned bundle JSON.
/// Operational CatalogSkillItem and its install/update readers do not change.
package struct SkillCatalogReferenceDocument: Decodable, Equatable {
    package let catalog: AgentResourceCatalogDocument
    package let referenceHistory: SkillCatalogReferenceHistoryInput
    package let manualReferences: SkillCatalogManualReferencesInput
    package let skillGuides: SkillCatalogGuideSupplement?
    package var checks: [SkillCatalogLocalCheck] = []
    package var skills: [CatalogSkillItem] { catalog.skills }
    package var updatedAt: String { catalog.updatedAt }

    private enum CodingKeys: String, CodingKey { case referenceHistory, manualReferences, skillGuides }

    /// - Input: one decoder for the named reference bundle document.
    /// - Output: current catalog and independent optional reference sections.
    /// - What: malformed reference data does not erase the valid current catalog.
    /// - Dependencies: existing catalog schema, literal metadata records.
    package init(from decoder: Decoder) throws {
        catalog = try AgentResourceCatalogDocument(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        do {
            skillGuides = try values.decodeIfPresent(SkillCatalogGuideSupplement.self, forKey: .skillGuides)
        } catch {
            skillGuides = nil
        }
        do {
            let records = try values.decodeIfPresent([SkillCatalogReferenceRevisionRecord].self, forKey: .referenceHistory)
            referenceHistory = records.map { .recorded($0) } ?? .unrecorded
        } catch {
            referenceHistory = .unavailable
        }
        do {
            let records = try values.decodeIfPresent([SkillCatalogManualReferenceRecord].self, forKey: .manualReferences)
            manualReferences = records.map { .recorded($0) } ?? .unrecorded
        } catch {
            manualReferences = .unavailable
        }
    }

    /// - Input: already supplied, local JSON bytes.
    /// - Output: one passive reference document.
    /// - What: no location discovery, networking or active resource loader.
    /// - Dependencies: JSONDecoder.
    package static func decode(_ data: Data) throws -> SkillCatalogReferenceDocument {
        try JSONDecoder().decode(Self.self, from: data)
    }
}

package struct SkillCatalogReferenceVersionDetails: Equatable {
    package let name: String
    package let description: String
    package let category: String?
    package let provenance: SkillCatalogDeclaredProvenance
    package let author: String?
    package let editedAt: String?
    package let verifiedAt: String?
}

package struct SkillCatalogStoredReferenceVersion: Equatable, Identifiable {
    package let version: String
    package let details: SkillCatalogReferenceVersionDetails
    package var id: String { version }
}

package struct SkillCatalogReferenceArchive: Equatable {
    package let versions: [SkillCatalogStoredReferenceVersion]
    package let hasUnavailableRecords: Bool
    package static let unrecorded = Self(versions: [], hasUnavailableRecords: false)
    package static let pageSize = 100
    package var pageCount: Int { versions.isEmpty ? 0 : (versions.count - 1) / Self.pageSize + 1 }

    /// - Input: a requested page in the actual stored declaration order.
    /// - Output: one clamped page of no more than 100 records.
    /// - What: a large archive never expands every option in the picker.
    /// - Dependencies: bounded Array slice.
    package func page(_ requested: Int) -> [SkillCatalogStoredReferenceVersion] {
        let canonical = min(max(0, requested), max(0, pageCount - 1))
        let start = canonical * Self.pageSize
        let end = start + min(Self.pageSize, versions.count - start)
        return Array(versions[start..<end])
    }

    /// - Input: manual page and up to two exact already selected tags.
    /// - Output: one page plus selected records on other pages, with no duplicates.
    /// - What: changes the picker page without dropping the user's comparison.
    /// - Dependencies: exact UTF-8 revision identity.
    package func pickerVersions(page requested: Int, first: SkillCatalogReferenceVersionChoice,
                                second: SkillCatalogReferenceVersionChoice?) -> [SkillCatalogStoredReferenceVersion] {
        var options = page(requested)
        for choice in [Optional(first), second] {
            guard case .stored(let version)? = choice,
                  !options.contains(where: { $0.version.utf8.elementsEqual(version.utf8) }),
                  let selected = versions.first(where: { $0.version.utf8.elementsEqual(version.utf8) }) else { continue }
            options.append(selected)
        }
        return options
    }
}

package enum SkillCatalogReferenceVersionChoice: Hashable {
    case catalogEntry
    case stored(String)
}

package struct SkillCatalogReferenceVersionComparison: Equatable {
    package let first: SkillCatalogReferenceVersionDetails
    package let second: SkillCatalogReferenceVersionDetails
}

/// One compact metadata index for the current reference inventory.
/// No history is attached to a different ID or ambiguous revision.
package struct SkillCatalogReferenceHistoryIndex {
    private let recordsByID: [String: [SkillCatalogReferenceRevisionRecord]]
    private let sourceUnavailable: Bool

    /// - Input: only explicitly supplied optional reference records.
    /// - Output: read-only grouping, preserving declaration order per ID.
    /// - What: does not select any resource or infer recency.
    /// - Dependencies: Dictionary grouping.
    package init(_ input: SkillCatalogReferenceHistoryInput) {
        switch input {
        case .unrecorded:
            recordsByID = [:]
            sourceUnavailable = false
        case .unavailable:
            recordsByID = [:]
            sourceUnavailable = true
        case .recorded(let records):
            recordsByID = Dictionary(grouping: records, by: \.skillID)
            sourceUnavailable = false
        }
    }

    /// - Input: an existing current card's original and normalized identity.
    /// - Output: unambiguous separately declared versions, or honest unknown.
    /// - What: denies foreign IDs, blank versions and collisions, even Unicode aliases.
    /// - Dependencies: exact UTF-8 identity and stable catalog grouping.
    package func archive(for skill: CatalogSkillItem, normalizedID: String) -> SkillCatalogReferenceArchive {
        if sourceUnavailable { return .init(versions: [], hasUnavailableRecords: true) }
        guard skill.id.utf8.elementsEqual(normalizedID.utf8),
              !normalizedID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return .init(versions: [], hasUnavailableRecords: recordsByID[normalizedID] != nil)
        }
        guard let candidates = recordsByID[normalizedID] else { return .unrecorded }
        let exact = candidates.filter { $0.skillID.utf8.elementsEqual(normalizedID.utf8) }
        var counts: [String: Int] = [:]
        for record in exact {
            if let version = SkillCatalogManualBrowseLogic.nonEmpty(record.version) {
                counts[version, default: 0] += 1
            }
        }
        let current = SkillCatalogManualBrowseLogic.nonEmpty(skill.version)
        let versions = exact.compactMap { record -> SkillCatalogStoredReferenceVersion? in
            guard let version = SkillCatalogManualBrowseLogic.nonEmpty(record.version),
                  version.utf8.elementsEqual(record.version.utf8),
                  !version.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  counts[version] == 1, version != current,
                  let name = SkillCatalogManualBrowseLogic.nonEmpty(record.name) else { return nil }
            return project(record, version: version, name: name)
        }
        return .init(versions: versions, hasUnavailableRecords: versions.count != candidates.count)
    }

    /// - Input: one admitted literal revision record and validated labels.
    /// - Output: its own reference details, without borrowing current provenance.
    /// - What: trims declared metadata, does not verify author or dates.
    /// - Dependencies: descriptive metadata normalization.
    private func project(_ record: SkillCatalogReferenceRevisionRecord, version: String,
                         name: String) -> SkillCatalogStoredReferenceVersion {
        let metadata = SkillCatalogDeclaredProvenance(
            version: version, declaredSource: SkillCatalogManualBrowseLogic.nonEmpty(record.sourceRepo),
            declaredRequirements: SkillCatalogManualBrowseLogic.declaredRequirements(record.dependencies))
        let details = SkillCatalogReferenceVersionDetails(
            name: name, description: record.description,
            category: SkillCatalogManualBrowseLogic.nonEmpty(record.category), provenance: metadata,
            author: SkillCatalogManualBrowseLogic.nonEmpty(record.author),
            editedAt: SkillCatalogManualBrowseLogic.nonEmpty(record.editedAt),
            verifiedAt: SkillCatalogManualBrowseLogic.nonEmpty(record.verifiedAt))
        return .init(version: version, details: details)
    }
}

extension SkillCatalogReferenceCard {
    /// - Input: two manually chosen distinct entries on this exact card.
    /// - Output: both stored descriptions or no comparison when one is unknown.
    /// - What: never manufactures historical details or infers newer/compatible.
    /// - Dependencies: exact version identity and the card's own archive.
    package func compareVersions(_ first: SkillCatalogReferenceVersionChoice,
                                 _ second: SkillCatalogReferenceVersionChoice) -> SkillCatalogReferenceVersionComparison? {
        guard first != second, let left = versionDetails(first), let right = versionDetails(second) else { return nil }
        return .init(first: left, second: right)
    }

    /// - Input: the current card tag or exact recorded version label.
    /// - Output: that entry only; missing/foreign labels return nil.
    /// - What: current catalog metadata has no invented author or verification dates.
    /// - Dependencies: card provenance, exact UTF-8 version match.
    private func versionDetails(_ choice: SkillCatalogReferenceVersionChoice) -> SkillCatalogReferenceVersionDetails? {
        switch choice {
        case .catalogEntry:
            return .init(name: name, description: description, category: category, provenance: provenance,
                         author: nil, editedAt: nil, verifiedAt: nil)
        case .stored(let version):
            return referenceArchive.versions.first { $0.version.utf8.elementsEqual(version.utf8) }?.details
        }
    }
}
