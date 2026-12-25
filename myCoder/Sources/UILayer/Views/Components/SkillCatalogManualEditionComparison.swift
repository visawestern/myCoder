import Foundation

/// One explicitly disclosed manual edition and its exact current controls.
package struct SkillCatalogManualComparisonReceipt: Equatable {
    package let anchorID: String
    package let pageRevision: UUID
    package let detailVisit: UUID
    package let controlsRevision: UUID
}

package enum SkillCatalogManualComparisonAction {
    case choose(String)
    case selectPage(Int)
    case clear
}

/// A bounded page of alternatives and an explicitly chosen second edition.
package struct SkillCatalogManualComparisonPresentation {
    package let receipt: SkillCatalogManualComparisonReceipt
    package let anchor: SkillCatalogReferenceCard
    package let options: [SkillCatalogReferenceCard]
    package let second: SkillCatalogReferenceCard?
    package let pageIndex: Int
    package let pageCount: Int
    package let totalOptions: Int
    package let firstDisplayed: Int
    package let lastDisplayed: Int
}

/// Independent read-only comparison state. No operational catalog is used.
struct SkillCatalogManualEditionComparison {
    private static let pageSize = 100
    private let anchor: SkillCatalogReferenceCard
    private let alternatives: [SkillCatalogReferenceCard]
    private let pageRevision: UUID
    private let detailVisit = UUID()
    private var controlsRevision = UUID()
    private var pageIndex = 0
    private var second: SkillCatalogReferenceCard?

    /// - Input: validated passive manual cards from the immutable inventory.
    /// - Output: stable exact guide groups, never operational catalog entries.
    /// - What: builds the index once alongside the existing manual inventory.
    /// - Dependencies: projected manual-only edition metadata.
    static func groups(_ cards: [SkillCatalogReferenceCard]) -> [String: [SkillCatalogReferenceCard]] {
        var groups: [String: [SkillCatalogReferenceCard]] = [:]
        for card in cards {
            guard let manual = card.manualReference else { continue }
            groups[manual.guideID, default: []].append(card)
        }
        return groups
    }

    /// - Input: an explicitly opened edition and its validated same-guide group.
    /// - Output: fresh comparison visit or nil when no second edition exists.
    /// - What: admits only a unique anchor and distinct exact manual editions.
    /// - Dependencies: validated byte-exact guide and edition IDs.
    init?(anchor: SkillCatalogReferenceCard, group: [SkillCatalogReferenceCard], pageRevision: UUID) {
        guard let guide = anchor.manualReference?.guideID,
              group.filter({ $0.id.utf8.elementsEqual(anchor.id.utf8) }).count == 1 else { return nil }
        let alternatives = group.filter { candidate in
            candidate.manualReference?.guideID.utf8.elementsEqual(guide.utf8) == true
                && !candidate.id.utf8.elementsEqual(anchor.id.utf8)
        }
        guard !alternatives.isEmpty else { return nil }
        self.anchor = anchor
        self.alternatives = alternatives
        self.pageRevision = pageRevision
    }

    var presentation: SkillCatalogManualComparisonPresentation {
        let start = pageIndex * Self.pageSize
        let end = min(alternatives.count, start + Self.pageSize)
        return .init(receipt: .init(anchorID: anchor.id, pageRevision: pageRevision,
                                    detailVisit: detailVisit, controlsRevision: controlsRevision),
                     anchor: anchor, options: Array(alternatives[start..<end]), second: second,
                     pageIndex: pageIndex, pageCount: (alternatives.count - 1) / Self.pageSize + 1,
                     totalOptions: alternatives.count, firstDisplayed: start + 1, lastDisplayed: end)
    }

    /// - Input: displayed comparison choice and exact presentation receipt.
    /// - Output: accepted change to the second edition or bounded option page.
    /// - What: stale, foreign, same-anchor and non-visible choices cannot change the pair.
    /// - Dependencies: exact receipt and current bounded same-guide page.
    mutating func apply(_ action: SkillCatalogManualComparisonAction,
                        presented: SkillCatalogManualComparisonReceipt) {
        let current = presentation
        guard presented == current.receipt,
              presented.anchorID.utf8.elementsEqual(anchor.id.utf8) else { return }
        switch action {
        case .choose(let id):
            guard let choice = current.options.first(where: { $0.id.utf8.elementsEqual(id.utf8) }),
                  second?.id.utf8.elementsEqual(id.utf8) != true else { return }
            second = choice
        case .selectPage(let page):
            guard page >= 0, page < current.pageCount, page != pageIndex else { return }
            pageIndex = page
        case .clear:
            guard second != nil else { return }
            second = nil
        }
        controlsRevision = UUID()
    }
}
