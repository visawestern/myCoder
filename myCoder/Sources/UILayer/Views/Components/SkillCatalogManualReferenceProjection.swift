import Foundation

package struct SkillCatalogManualReferenceMetadata: Equatable {
    package let guideID: String
    package let stackTags: [String]
    package let taskTags: [String]
    package let author: String?
    package let editedAt: String?
    package let guideSections: SkillCatalogManualGuideSections
    package let supplement: SkillCatalogGuideSupplement.Origin?
    package let stackSupport: SkillCatalogStackSupport

    /// - Input: one edition, its author, tags, declared sections and optional annotation origin.
    /// - Output: metadata bound to that exact edition.
    /// - What: never imports a compatibility claim from a neighbouring edition.
    /// - Dependencies: SkillCatalogStackSupport.
    init(guideID: String, version: String, stackTags: [String], taskTags: [String], author: String?,
         editedAt: String?, guideSections: SkillCatalogManualGuideSections,
         supplement: SkillCatalogGuideSupplement.Origin? = nil) {
        self.guideID = guideID
        self.stackTags = stackTags
        self.taskTags = taskTags
        self.author = author
        self.editedAt = editedAt
        self.guideSections = guideSections
        self.supplement = supplement
        stackSupport = .init(guideID: guideID, version: version, editedAt: editedAt, sections: guideSections)
    }
}

/// Independent read-only authored editions; no operational skill is created.
/// Exact ASCII identity/tag keys keep distinct guides and editions unambiguous.
struct SkillCatalogManualReferenceProjection {
    let cards: [SkillCatalogReferenceCard]
    let rejectedCount: Int
    let unavailable: Bool

    /// - Input: optional passive declarations and reserved catalog identities.
    /// - Output: admitted manual cards and honest unavailable/rejected status.
    /// - What: preserves declaration order, rejecting collisions and duplicate editions.
    /// - Dependencies: exact composite key and bounded literal metadata.
    init(_ input: SkillCatalogManualReferencesInput, catalogIDs: Set<String>) {
        switch input {
        case .unrecorded, .unavailable:
            cards = []
            rejectedCount = 0
            unavailable = input == .unavailable
        case .recorded(let records):
            unavailable = false
            let candidates = records.compactMap { record -> (id: String, record: SkillCatalogManualReferenceRecord)? in
                guard let id = Self.editionID(record), !catalogIDs.contains(id),
                      !catalogIDs.contains(record.id) else { return nil }
                return (id, record)
            }
            let counts = Dictionary(grouping: candidates, by: { $0.id }).mapValues { $0.count }
            let admitted = candidates.compactMap { candidate -> SkillCatalogReferenceCard? in
                guard counts[candidate.id] == 1 else { return nil }
                return Self.card(candidate.record, id: candidate.id)
            }
            cards = admitted
            rejectedCount = records.count - admitted.count
        }
    }

    /// - Input: a manual guide's own ID and declared version.
    /// - Output: namespaced edition key or nil for invalid labels.
    /// - What: distinguishes explicit versions without inferring latest or historic status.
    /// - Dependencies: bounded ASCII tokens.
    private static func editionID(_ record: SkillCatalogManualReferenceRecord) -> String? {
        guard record.id.hasPrefix("manual-"), record.id.utf8.count > 7,
              token(record.id), token(record.version, allowDot: true),
              let first = record.version.utf8.first, (48...57).contains(first) else {
            return nil
        }
        return "manual-reference:\(record.id)@\(record.version)"
    }

    /// - Input: literal ID, tag or version label.
    /// - Output: bounded lower-case ASCII key, with dots permitted for versions only.
    /// - What: prevents separator and Unicode-alias collisions.
    /// - Dependencies: UTF8 byte validation.
    static func token(_ value: String, allowDot: Bool = false) -> Bool {
        let bytes = value.utf8
        guard (1...64).contains(bytes.prefix(65).count), let first = bytes.first, let last = bytes.last else { return false }
        let alphanumeric: (UInt8) -> Bool = { (97...122).contains($0) || (48...57).contains($0) }
        guard alphanumeric(first), alphanumeric(last) else { return false }
        return bytes.allSatisfy { byte in
            alphanumeric(byte) || byte == 45 || (allowDot && byte == 46)
        }
    }

    /// - Input: independently declared stack/task tags.
    /// - Output: whether all keys are valid and unique.
    /// - What: rejects empty or ambiguous tag groups, never infers a stack.
    /// - Dependencies: token and Set.
    static func validTags(_ tags: [String]) -> Bool {
        (1...12).contains(tags.count) && tags.allSatisfy { token($0) } && Set(tags).count == tags.count
    }

    /// - Input: a descriptive field, byte limit and optional line-break permission.
    /// - Output: supplied nonblank, printable bounded label or nil.
    /// - What: excludes malformed text without synthesizing metadata.
    /// - Dependencies: UTF8 and control character validation.
    static func boundedLabel(_ value: String?, limit: Int, multiline: Bool = false) -> String? {
        guard let value, value.utf8.prefix(limit + 1).count <= limit,
              SkillCatalogManualBrowseLogic.nonEmpty(value) != nil,
              !value.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && !(multiline && ($0.value == 10 || $0.value == 9))
              }) else { return nil }
        return value
    }

    /// - Input: the independently admitted manual guide edition and exact passive key.
    /// - Output: separate descriptive card with no archive or active resource payload.
    /// - What: bounds prose/metadata and leaves absent, invalid requirements unknown.
    /// - Dependencies: literal tags, boundedLabel and declaredRequirements.
    private static func card(_ record: SkillCatalogManualReferenceRecord, id: String) -> SkillCatalogReferenceCard? {
        guard let name = boundedLabel(record.name, limit: 256),
              let description = boundedLabel(record.description, limit: 8192, multiline: true),
              let category = boundedLabel(record.category, limit: 128),
              validTags(record.stackTags), validTags(record.taskTags) else { return nil }
        let requirements: [String]? = SkillCatalogManualBrowseLogic.declaredRequirements(record.requirements).flatMap { values in
            values.count <= 20 && values.allSatisfy { boundedLabel($0, limit: 256) != nil } ? values : nil
        }
        let metadata = SkillCatalogManualReferenceMetadata(
            guideID: record.id, version: record.version, stackTags: record.stackTags, taskTags: record.taskTags,
            author: boundedLabel(record.author, limit: 256), editedAt: boundedLabel(record.editedAt, limit: 64),
            guideSections: .init(record.guideSections))
        return .init(id: id, name: name, description: description, category: category,
                     provenance: .init(version: record.version, declaredSource: boundedLabel(record.source, limit: 512),
                                       declaredRequirements: requirements),
                     referenceArchive: .unrecorded, manualReference: metadata)
    }
}

