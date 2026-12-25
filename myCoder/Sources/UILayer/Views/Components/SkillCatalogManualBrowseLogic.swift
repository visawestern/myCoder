import Foundation
import MyCoderStorage

/// Declared catalog fields only; none establishes compatibility or verification.
package struct SkillCatalogDeclaredProvenance: Equatable {
    package let version: String?
    package let declaredSource: String?
    /// nil: missing/invalid declaration, []: explicitly empty list.
    package let declaredRequirements: [String]?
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
    /// - What: filters descriptive metadata and declared requirements as literal browse text only.
    /// - Dependencies: provenance, nonEmpty.
    package static func filter(_ skills: [CatalogSkillItem], query: String,
                               category: String?) -> [CatalogSkillItem] {
        let words = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return skills.filter { skill in
            guard category == nil || nonEmpty(skill.category) == category else { return false }
            guard !words.isEmpty else { return true }
            let declared = provenance(for: skill)
            let fields = [skill.id, skill.name, skill.description, skill.category,
                          declared.version ?? "", declared.declaredSource ?? ""]
                + (declared.declaredRequirements ?? [])
            return matchesWords(words, fields: fields)
        }
    }

    /// - Input: typed words and displayed descriptive fields.
    /// - Output: true when every word appears in at least one field.
    /// - What: preserves the manual, case-insensitive text filter for reference pages.
    /// - Dependencies: String.localizedCaseInsensitiveContains.
    fileprivate static func matchesWords(_ words: [String], fields: [String]) -> Bool {
        words.allSatisfy { word in
            fields.contains { $0.localizedCaseInsensitiveContains(word) }
        }
    }

    /// - Input: one catalog record.
    /// - Output: declared data with absent/blank values retained as unknown.
    /// - What: copies only the version, source and requirements already declared.
    /// - Dependencies: nonEmpty, declaredRequirements.
    package static func provenance(for skill: CatalogSkillItem) -> SkillCatalogDeclaredProvenance {
        SkillCatalogDeclaredProvenance(version: nonEmpty(skill.version),
                                       declaredSource: nonEmpty(skill.sourceRepo),
                                       declaredRequirements: declaredRequirements(skill.dependencies))
    }

    /// - Input: the catalog's optional requirement labels.
    /// - Output: nil for an absent/invalid declaration; explicit empty stays empty.
    /// - What: trims labels without inferring platform compatibility or probing a dependency.
    /// - Dependencies: nonEmpty.
    package static func declaredRequirements(_ values: [String]?) -> [String]? {
        guard let values else { return nil }
        let labels = values.compactMap { nonEmpty($0) }
        return labels.count == values.count ? labels : nil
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

/// Compact, passive row data. Resource bodies, paths, and management fields
/// are deliberately not retained by the reference list.
package struct SkillCatalogReferenceCard: Equatable, Identifiable {
    package let id: String
    package let name: String
    package let description: String
    package let category: String?
    package let provenance: SkillCatalogDeclaredProvenance
    package let referenceArchive: SkillCatalogReferenceArchive
    /// Present only for an authored manual-only edition, never a catalog skill.
    package let manualReference: SkillCatalogManualReferenceMetadata?

    package init(id: String, name: String, description: String, category: String?,
                 provenance: SkillCatalogDeclaredProvenance, referenceArchive: SkillCatalogReferenceArchive,
                 manualReference: SkillCatalogManualReferenceMetadata? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.category = category
        self.provenance = provenance
        self.referenceArchive = referenceArchive
        self.manualReference = manualReference
    }
}

/// A manual filter of declared version text only, not compatibility or recency.
package enum SkillCatalogManualVersionFilter: Hashable {
    case all
    case unrecorded
    case declared(String)
}

/// The user's manual browse position. Changes to the filter reset pagination
/// before the next render rather than showing an old page of a new result.
package struct SkillCatalogManualBrowseSelection: Equatable {
    package private(set) var query = ""
    package private(set) var category: String?
    package private(set) var stack: String?
    package private(set) var task: String?
    package private(set) var versionFilter: SkillCatalogManualVersionFilter = .all
    package private(set) var pageIndex = 0

    package init() {}

    /// - Input: text typed in the reference search field.
    /// - Output: updated selection.
    /// - What: a changed query returns to the first reference page.
    /// - Dependencies: none.
    package mutating func setQuery(_ value: String) {
        guard query != value else { return }
        query = value
        pageIndex = 0
    }

    /// - Input: the user's chosen category, nil means all.
    /// - Output: updated selection.
    /// - What: selecting a different category returns to the first page.
    /// - Dependencies: none.
    package mutating func setCategory(_ value: String?) {
        guard category != value else { return }
        category = value
        pageIndex = 0
    }

    /// - Input: the user's exact declared stack tag or nil.
    /// - Output: updated selection at the first matching page.
    /// - What: a stack filter never matches undeclared catalog metadata.
    /// - Dependencies: none.
    package mutating func setStack(_ value: String?) {
        guard stack != value else { return }
        stack = value
        pageIndex = 0
    }

    /// - Input: the user's exact declared task tag or nil.
    /// - Output: updated selection at the first matching page.
    /// - What: a task filter never matches undeclared catalog metadata.
    /// - Dependencies: none.
    package mutating func setTask(_ value: String?) {
        guard task != value else { return }
        task = value
        pageIndex = 0
    }

    /// - Input: the user's exact declared version filter.
    /// - Output: updated selection.
    /// - What: changing the version filter resets manual pagination.
    /// - Dependencies: none.
    package mutating func setVersionFilter(_ value: SkillCatalogManualVersionFilter) {
        guard versionFilter != value else { return }
        versionFilter = value
        pageIndex = 0
    }

    /// - Input: explicitly selected zero-based page and last known page count.
    /// - Output: bounded reference page index.
    /// - What: clamps manual navigation without affecting the active filter.
    /// - Dependencies: Swift min/max.
    package mutating func selectPage(_ requested: Int, pageCount: Int) {
        pageIndex = min(max(0, requested), pageCount > 0 ? pageCount - 1 : 0)
    }
}

/// A single reference page and the exact total over the same manual filter.
package struct SkillCatalogManualPage: Equatable {
    package let cards: [SkillCatalogReferenceCard]
    package let totalMatches: Int
    package let pageIndex: Int
    package let pageCount: Int

    package var firstDisplayed: Int { cards.isEmpty ? 0 : pageIndex * SkillCatalogManualInventory.pageSize + 1 }
    package var lastDisplayed: Int { cards.isEmpty ? 0 : firstDisplayed + cards.count - 1 }
}

/// An immutable projection of the locally bundled descriptive metadata.
/// Invalid identities are not silently resolved to an arbitrary card.
package struct SkillCatalogManualInventory {
    package static let pageSize = 100
    package let updatedAt: String?
    package let categories: [String]
    package let declaredVersions: [String]
    package let stackTags: [String]
    package let taskTags: [String]
    package let catalogEntryCount: Int
    package let manualReferenceCount: Int
    package let manualReferencesUnavailable: Bool
    package let invalidCount: Int
    private let validCards: [SkillCatalogReferenceCard]

    /// - Input: decoded catalog, declared date, optional history and independent authored references.
    /// - Output: stable ordered cards and the count excluded for invalid or ambiguous identities.
    /// - What: excludes blank IDs/names and every conflicting duplicate ID.
    ///   Blank category, version, source or invalid requirements remain unknown.
    /// - Dependencies: SkillCatalogManualBrowseLogic metadata projection.
    package init(skills: [CatalogSkillItem], updatedAt: String? = nil,
                 referenceHistory: SkillCatalogReferenceHistoryInput = .unrecorded,
                 manualReferences: SkillCatalogManualReferencesInput = .unrecorded) {
        let history = SkillCatalogReferenceHistoryIndex(referenceHistory)
        var counts: [String: Int] = [:]
        for skill in skills {
            if let id = SkillCatalogManualBrowseLogic.nonEmpty(skill.id) {
                counts[id, default: 0] += 1
            }
        }
        let cards: [SkillCatalogReferenceCard] = skills.compactMap { item in
            guard let id = SkillCatalogManualBrowseLogic.nonEmpty(item.id), counts[id] == 1,
                  let name = SkillCatalogManualBrowseLogic.nonEmpty(item.name) else { return nil }
            return SkillCatalogReferenceCard(
                id: id, name: name, description: item.description,
                category: SkillCatalogManualBrowseLogic.nonEmpty(item.category),
                provenance: SkillCatalogManualBrowseLogic.provenance(for: item),
                referenceArchive: history.archive(for: item, normalizedID: id)
            )
        }
        let manual = SkillCatalogManualReferenceProjection(manualReferences, catalogIDs: Set(counts.keys))
        let combined = cards + manual.cards
        validCards = combined
        catalogEntryCount = cards.count
        manualReferenceCount = manual.cards.count
        manualReferencesUnavailable = manual.unavailable
        invalidCount = skills.count - cards.count + manual.rejectedCount
        categories = Set(combined.compactMap(\.category)).sorted()
        declaredVersions = Set(combined.compactMap { $0.provenance.version }).sorted()
        stackTags = Set(manual.cards.flatMap { $0.manualReference?.stackTags ?? [] }).sorted()
        taskTags = Set(manual.cards.flatMap { $0.manualReference?.taskTags ?? [] }).sorted()
        self.updatedAt = SkillCatalogManualBrowseLogic.nonEmpty(updatedAt)
    }

    /// - Input: the user's reference filter and requested page index.
    /// - Output: at most pageSize matching cards, exact result count, canonical page.
    /// - What: scans only already projected metadata in catalog order, keeping
    ///   the requested slice and a bounded final slice (for out-of-range requests).
    ///   No all-matches array is materialized; no sort or ranking changes order.
    /// - Dependencies: matches, pageSize.
    package func page(for selection: SkillCatalogManualBrowseSelection) -> SkillCatalogManualPage {
        let words = selection.query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let requested = max(0, selection.pageIndex)
        if words.isEmpty, selection.category == nil, selection.stack == nil, selection.task == nil,
           selection.versionFilter == .all {
            return unfilteredPage(requested: requested)
        }
        var requestedCards: [SkillCatalogReferenceCard] = []
        var trailingCards: [SkillCatalogReferenceCard] = []
        requestedCards.reserveCapacity(Self.pageSize)
        trailingCards.reserveCapacity(Self.pageSize)
        var count = 0
        for card in validCards where matches(card, words: words, selection: selection) {
            let current = count / Self.pageSize
            if count % Self.pageSize == 0 { trailingCards.removeAll(keepingCapacity: true) }
            trailingCards.append(card)
            if current == requested { requestedCards.append(card) }
            count += 1
        }
        let pageCount = count == 0 ? 0 : (count - 1) / Self.pageSize + 1
        let canonical = min(requested, pageCount > 0 ? pageCount - 1 : 0)
        return SkillCatalogManualPage(cards: canonical == requested ? requestedCards : trailingCards,
                                      totalMatches: count, pageIndex: canonical, pageCount: pageCount)
    }

    /// - Input: zero-based page for the unfiltered inventory.
    /// - Output: the ordered slice and exact count without a filter scan.
    /// - What: avoids traversing every card for unfiltered page navigation.
    /// - Dependencies: Array and pageSize.
    private func unfilteredPage(requested: Int) -> SkillCatalogManualPage {
        let count = validCards.count
        let pageCount = count == 0 ? 0 : (count - 1) / Self.pageSize + 1
        let canonical = min(requested, pageCount > 0 ? pageCount - 1 : 0)
        let start = canonical * Self.pageSize
        let end = start + min(Self.pageSize, count - start)
        return SkillCatalogManualPage(cards: Array(validCards[start..<end]),
                                      totalMatches: count, pageIndex: canonical, pageCount: pageCount)
    }

    /// - Input: a reference card, manual query words and exact selected filters.
    /// - Output: whether the card matches every word and all declared filters.
    /// - What: filters only literal metadata, never inferring stack compatibility.
    /// - Dependencies: exact selectors and String.localizedCaseInsensitiveContains.
    private func matches(_ card: SkillCatalogReferenceCard, words: [String],
                         selection: SkillCatalogManualBrowseSelection) -> Bool {
        guard selection.category == nil || card.category == selection.category else { return false }
        if let stack = selection.stack, card.manualReference?.stackTags.contains(stack) != true { return false }
        if let task = selection.task, card.manualReference?.taskTags.contains(task) != true { return false }
        switch selection.versionFilter {
        case .all:
            break
        case .unrecorded:
            guard card.provenance.version == nil else { return false }
        case .declared(let value):
            guard card.provenance.version == value else { return false }
        }
        guard !words.isEmpty else { return true }
        var fields = [card.id, card.name, card.description, card.category ?? "",
                      card.provenance.version ?? "", card.provenance.declaredSource ?? ""]
        fields.append(contentsOf: card.provenance.declaredRequirements ?? [])
        if let manual = card.manualReference {
            fields.append(contentsOf: manual.stackTags)
            fields.append(contentsOf: manual.taskTags)
        }
        return SkillCatalogManualBrowseLogic.matchesWords(words, fields: fields)
    }
}

/// A single manual browser owns one immutable inventory and its current page.
/// Rendering reads the stored page instead of rescanning the inventory.
/// No background retrieval, prefetching, all-matches cache or persistent state.
package struct SkillCatalogManualBrowseState {
    package let inventory: SkillCatalogManualInventory
    package private(set) var selection: SkillCatalogManualBrowseSelection
    package private(set) var page: SkillCatalogManualPage
    package private(set) var revision = UUID()

    package init(inventory: SkillCatalogManualInventory) {
        self.inventory = inventory
        let selection = SkillCatalogManualBrowseSelection()
        self.selection = selection
        page = inventory.page(for: selection)
    }

    /// - Input: directly typed human search text.
    /// - Output: a coherent selection and visible page.
    /// - What: updates only when the typed input differs.
    /// - Dependencies: SkillCatalogManualBrowseSelection.
    package mutating func setQuery(_ value: String) {
        var next = selection
        next.setQuery(value)
        publish(next)
    }

    /// - Input: the manually chosen category.
    /// - Output: a coherent selection and visible page.
    /// - What: updates only when the exact category differs.
    /// - Dependencies: SkillCatalogManualBrowseSelection.
    package mutating func setCategory(_ value: String?) {
        var next = selection
        next.setCategory(value)
        publish(next)
    }

    /// - Input: the manually chosen stack tag or nil.
    /// - Output: a coherent selection and visible page.
    /// - What: resets pagination on a changed declared stack filter.
    /// - Dependencies: SkillCatalogManualBrowseSelection.
    package mutating func setStack(_ value: String?) {
        var next = selection
        next.setStack(value)
        publish(next)
    }

    /// - Input: the manually chosen task tag or nil.
    /// - Output: a coherent selection and visible page.
    /// - What: resets pagination on a changed declared task filter.
    /// - Dependencies: SkillCatalogManualBrowseSelection.
    package mutating func setTask(_ value: String?) {
        var next = selection
        next.setTask(value)
        publish(next)
    }

    /// - Input: the user's exact declared version filter.
    /// - Output: a coherent selection and visible page.
    /// - What: updates only when the displayed version filter changes.
    /// - Dependencies: SkillCatalogManualBrowseSelection.
    package mutating func setVersionFilter(_ value: SkillCatalogManualVersionFilter) {
        var next = selection
        next.setVersionFilter(value)
        publish(next)
    }

    /// - Input: requested page and revision of the rendered page controls.
    /// - Output: bounded page for the same filter and inventory.
    /// - What: ignores an outdated button action after the query or inventory changes.
    /// - Dependencies: SkillCatalogManualPage.
    package mutating func selectPage(_ requested: Int, presentedRevision: UUID) {
        guard revision == presentedRevision else { return }
        var next = selection
        next.selectPage(requested, pageCount: page.pageCount)
        publish(next)
    }

    /// - Input: the requested selection.
    /// - Output: a page and revision for the actual current selection.
    /// - What: identical selections do not trigger another scan.
    /// - Dependencies: SkillCatalogManualInventory.page.
    private mutating func publish(_ next: SkillCatalogManualBrowseSelection) {
        guard next != selection else { return }
        let result = inventory.page(for: next)
        selection = next
        page = result
        revision = UUID()
    }
}

/// Read only a named resource owned by the supplied bundle; do not use the
/// general library loader's cross-bundle search and logging.
package enum SkillCatalogReferenceBundleLogic {
    /// - Input: the Storage resource bundle (or an isolated test bundle).
    /// - Output: decoded local catalog, nil when the named resource is unavailable.
    /// - What: permits the flattened resource or Catalog subdirectory in this
    ///   bundle only, rejecting paths resolving outside of its resource root.
    /// - Dependencies: Bundle URLs, Data(contentsOf:), SkillCatalogReferenceDocument.decode.
    package static func read(_ bundle: Bundle) -> SkillCatalogReferenceDocument? {
        guard let root = bundle.resourceURL?.standardizedFileURL.resolvingSymlinksInPath(),
              let file = bundle.url(forResource: "agent_resource_catalog", withExtension: "json")
                  ?? bundle.url(forResource: "agent_resource_catalog", withExtension: "json",
                                subdirectory: "Catalog") else { return nil }
        let resolved = file.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard root.isFileURL, resolved.isFileURL,
              resolved.path.hasPrefix(rootPath) else { return nil }
        do {
            return try SkillCatalogReferenceDocument.decode(Data(contentsOf: resolved))
        } catch {
            // The calling reference view displays an explicit unavailable state.
            // Do not log paths or return a fabricated empty catalog.
            return nil
        }
    }
}
