import Foundation

/// A single manual browser owns one immutable inventory and its current page.
/// Rendering reads the stored page instead of rescanning the inventory.
/// No background retrieval, prefetching, all-matches cache or persistent state.
package struct SkillCatalogManualBrowseState {
    package let inventory: SkillCatalogManualInventory
    package private(set) var selection: SkillCatalogManualBrowseSelection
    package private(set) var page: SkillCatalogManualPage
    package private(set) var revision = UUID()
    package private(set) var expandedManualID: String?
    private var manualComparison: SkillCatalogManualEditionComparison?

    package var comparisonPresentation: SkillCatalogManualComparisonPresentation? { manualComparison?.presentation }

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

    /// - Input: a manually chosen guide's exact edition ID and displayed page revision.
    /// - Output: at most one current manual card expanded, or its details closed.
    /// - What: rejects stale, foreign, active and off-page IDs without selecting any skill.
    /// - Dependencies: bounded current page and byte-exact manual identity.
    package mutating func toggleManualDetail(cardID: String, presentedRevision: UUID) {
        guard revision == presentedRevision,
              let card = page.cards.first(where: {
                  $0.manualReference != nil && $0.id.utf8.elementsEqual(cardID.utf8)
              }) else { return }
        if expandedManualID?.utf8.elementsEqual(cardID.utf8) == true {
            expandedManualID = nil
            manualComparison = nil
        } else {
            expandedManualID = cardID
            manualComparison = inventory.comparison(for: card, pageRevision: revision)
        }
    }

    /// - Input: explicit same-guide action with the exact comparison receipt.
    /// - Output: local selected pair or option page, never a skill selection.
    /// - What: rejects an earlier filter/page, disclosure visit or comparison control.
    /// - Dependencies: current manual detail and SkillCatalogManualEditionComparison.
    package mutating func applyManualComparison(_ action: SkillCatalogManualComparisonAction,
                                                presented: SkillCatalogManualComparisonReceipt) {
        guard revision == presented.pageRevision,
              expandedManualID?.utf8.elementsEqual(presented.anchorID.utf8) == true else { return }
        manualComparison?.apply(action, presented: presented)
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
        expandedManualID = nil
        manualComparison = nil
        revision = UUID()
    }
}
