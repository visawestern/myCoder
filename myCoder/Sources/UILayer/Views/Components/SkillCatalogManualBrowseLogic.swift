import Foundation
import MyCoderStorage

/// Declared catalog fields only; neither field establishes compatibility or verification.
package struct SkillCatalogDeclaredProvenance: Equatable {
    package let version: String?
    package let declaredSource: String?
}

/// The human-operated, read-only skill reference catalog's local listing filter.
/// It does not select material for model context, open sources, or change installed resources.
package enum SkillCatalogManualBrowseLogic {
    /// - Input: the visible catalog records.
    /// - Output: distinct, non-empty original category labels, in stable order.
    /// - What: lists the declared browse categories without opening resource content.
    /// - Dependencies: nonEmpty.
    package static func categories(_ skills: [CatalogSkillItem]) -> [String] {
        Set(skills.compactMap { nonEmpty($0.category) }).sorted()
    }

    /// - Input: catalog records, user's typed query and optional exact category.
    /// - Output: matching records in catalog order (no ranking or compatibility inference).
    /// - What: filters descriptive metadata in response to user-supplied browse input only.
    /// - Dependencies: provenance, nonEmpty.
    package static func filter(_ skills: [CatalogSkillItem], query: String,
                               category: String?) -> [CatalogSkillItem] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return skills.filter { skill in
            guard category == nil || nonEmpty(skill.category) == category else { return false }
            let declared = provenance(for: skill)
            let fields = [skill.id, skill.name, skill.description, skill.category,
                          declared.version ?? "", declared.declaredSource ?? ""]
            return words.allSatisfy { word in
                fields.contains { $0.localizedCaseInsensitiveContains(word) }
            }
        }
    }

    /// - Input: one catalog record.
    /// - Output: declared data with absent/blank values retained as unknown.
    /// - What: copies only the version and source already declared for this card.
    /// - Dependencies: nonEmpty.
    package static func provenance(for skill: CatalogSkillItem) -> SkillCatalogDeclaredProvenance {
        SkillCatalogDeclaredProvenance(version: nonEmpty(skill.version),
                                       declaredSource: nonEmpty(skill.sourceRepo))
    }

    /// - Input: supplied catalog text.
    /// - Output: trimmed nonempty text or nil.
    /// - What: prevents blank metadata from masquerading as a recorded value.
    /// - Dependencies: Foundation whitespace trimming.
    package static func nonEmpty(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Read only a named resource owned by the supplied bundle; do not use the
/// general library loader's cross-bundle search and logging.
package enum SkillCatalogReferenceBundleLogic {
    /// - Input: the Storage resource bundle (or an isolated test bundle).
    /// - Output: decoded local catalog, nil when the named resource is unavailable.
    /// - What: permits the flattened resource or Catalog subdirectory in this
    ///   bundle only, rejecting paths resolving outside of its resource root.
    /// - Dependencies: Bundle URLs, Data(contentsOf:), AgentResourceCatalog.load(from:).
    package static func read(_ bundle: Bundle) -> AgentResourceCatalogDocument? {
        guard let root = bundle.resourceURL?.standardizedFileURL.resolvingSymlinksInPath(),
              let file = bundle.url(forResource: "agent_resource_catalog", withExtension: "json")
                  ?? bundle.url(forResource: "agent_resource_catalog", withExtension: "json",
                                subdirectory: "Catalog") else { return nil }
        let resolved = file.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard root.isFileURL, resolved.isFileURL,
              resolved.path.hasPrefix(rootPath) else { return nil }
        do {
            return try AgentResourceCatalog.load(from: Data(contentsOf: resolved))
        } catch {
            // The calling reference view displays an explicit unavailable state.
            // Do not log paths or return a fabricated empty catalog.
            return nil
        }
    }
}
