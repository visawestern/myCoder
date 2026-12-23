// Synthetic acceptance probe for the visible reference directory only.
// It compiles against the isolated, existing display-search predicate; no app,
// installed resources, registry, files, provider calls or tools are used.
import Foundation

private enum Rendering: Equatable { case native, staticPage, scriptRendered }
private enum Compatibility: Equatable { case compatible, incompatible, unknown }

private struct ReferenceCard {
    let item: CatalogSkillItem
    let platform: String
    let technology: String
    let supportedVersions: Set<String>?
    let rendering: Rendering
    // These are fictional fixture metadata, not production catalog fields.
    let author: String
    let editedAt: String
    let checkedAt: String?

    func compatibility(with version: String) -> Compatibility {
        guard checkedAt != nil, let supportedVersions else { return .unknown }
        return supportedVersions.contains(version) ? .compatible : .incompatible
    }
}

private struct UserFilter {
    var text = ""
    var platform: String?
    var technology: String?
    var stackVersion: String?
    var guideVersion: String?
    var rendering: Rendering?
    var compatibility: Compatibility?

    // Ordinary, explicit user-selected facets. No ranking or automatic selection.
    func matches(_ card: ReferenceCard) -> Bool {
        if let platform, platform != card.platform { return false }
        if let technology, technology != card.technology { return false }
        if let guideVersion, guideVersion != card.item.version { return false }
        if let rendering, rendering != card.rendering { return false }
        if let compatibility {
            guard let version = stackVersion, card.compatibility(with: version) == compatibility else {
                return false
            }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || [card.item.name, card.item.description, card.item.category, card.item.id]
            .contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}

private struct ListingPage {
    let totalMatches: Int
    let rows: [ReferenceCard]
}

private enum DisplayProbe {
    // Model for the proposed browsing contract, not production wiring.
    static func page(_ cards: [ReferenceCard], filter: UserFilter, pageIndex: Int, pageSize: Int) -> ListingPage {
        precondition(pageIndex >= 0 && pageSize > 0)
        let matches = cards.filter(filter.matches)
        let start = min(pageIndex * pageSize, matches.count)
        let end = min(start + pageSize, matches.count)
        return ListingPage(totalMatches: matches.count, rows: Array(matches[start..<end]))
    }
}

@main
struct CatalogSearchProbe {
    static func main() {
        do {
            for size in [5_000, 20_000] { try run(rows: size) }
            print("C01_SYNTHETIC_RESULT=PASS")
        } catch {
            print("C01_SYNTHETIC_RESULT=FAIL: \(error)")
            exit(1)
        }
    }

    struct Mismatch: Error, CustomStringConvertible { let description: String }

    private static func check(_ condition: Bool, _ label: String) throws {
        if !condition { throw Mismatch(description: label) }
    }

    private static func card(
        _ id: String, _ title: String, category: String, platform: String, technology: String,
        guideVersion: String, supported: Set<String>?, checked: String?, rendering: Rendering = .native
    ) -> ReferenceCard {
        ReferenceCard(
            item: CatalogSkillItem(id: id, name: title, description: "Fictional layout example",
                                   category: category, version: guideVersion, sourceRepo: "fixture-only/reference"),
            platform: platform, technology: technology, supportedVersions: supported, rendering: rendering,
            author: "Fictional author", editedAt: "2026-06-02", checkedAt: checked
        )
    }

    private static func fixture(rows: Int) -> [ReferenceCard] {
        let controls = [
            card("mac-wrap-stable", "Long code line", category: "SwiftUI macOS", platform: "macOS",
                 technology: "SwiftUI", guideVersion: "guide-2", supported: ["26.0"], checked: "2026-05-01"),
            card("mac-wrap-old", "Long code line", category: "SwiftUI macOS", platform: "macOS",
                 technology: "SwiftUI", guideVersion: "guide-1", supported: ["15.0"], checked: "2026-03-01"),
            card("mac-wrap-unknown", "Long code line", category: "SwiftUI macOS", platform: "macOS",
                 technology: "SwiftUI", guideVersion: "guide-3", supported: ["26.0"], checked: nil),
            card("ios-wrap-stable", "Long code line", category: "SwiftUI iOS", platform: "iOS",
                 technology: "SwiftUI", guideVersion: "guide-2", supported: ["26.0"], checked: "2026-05-01"),
            card("web-doc-static", "Long text layout", category: "Web", platform: "Browser",
                 technology: "HTML", guideVersion: "guide-1", supported: ["2026.2"], checked: "2026-01-01",
                 rendering: .staticPage),
            card("web-doc-dynamic", "Long text layout", category: "Web", platform: "Browser",
                 technology: "HTML", guideVersion: "guide-1", supported: nil, checked: nil,
                 rendering: .scriptRendered),
            card("locale-decor", "Длинная строка", category: "Typography", platform: "Print",
                 technology: "Typography", guideVersion: "guide-1", supported: nil, checked: nil)
        ]
        // Plausible display cards; deliberately no match for controls' key terms.
        return controls + (0..<(rows - controls.count)).map { i in
            card("print-\(i)", "Sample layout \(i)", category: "Paper and colour",
                 platform: "Print", technology: "Typography", guideVersion: "guide-1",
                 supported: nil, checked: nil)
        }
    }

    private static func run(rows: Int) throws {
        let cards = fixture(rows: rows)
        let items = cards.map(\.item)
        try check(Set(items.map(\.id)).count == rows, "duplicate fixture identity")
        let swiftIDs = ["mac-wrap-stable", "mac-wrap-old", "mac-wrap-unknown", "ios-wrap-stable"]
        let macIDs = Array(swiftIDs.prefix(3))

        // Prove exact limits of the existing predicate, not a proposed behavior.
        let cases: [(String, [String])] = [
            ("  SwIfTUI  ", swiftIDs),
            ("macOS", macIDs),
            ("  ДЛИННАЯ СТРОКА  ", ["locale-decor"]),
            ("guide-2", []),   // guide version absent from the existing searchable fields
            ("26.0", []),      // no distinct real stack-version facet in the existing UI
            ("fixture-only/reference", []), // source absent from existing searchable fields
            ("not-a-fixture-card", [])
        ]
        for (query, ids) in cases {
            let actual = AgentResourceLibraryLogic.filterSkills(items, query: query).map(\.id)
            try check(actual == ids, "existing display predicate: \(query)")
        }
        let all = AgentResourceLibraryLogic.filterSkills(items, query: "  ")
        try check(all == items, "whitespace must keep original list")

        // Demonstration acceptance: old known mismatched version and unknown
        // verification history never gain a green compatibility outcome.
        for (status, expected) in [(Compatibility.compatible, "mac-wrap-stable"),
                                   (.incompatible, "mac-wrap-old"), (.unknown, "mac-wrap-unknown")] {
            let manual = UserFilter(text: "Long code line", platform: "macOS", technology: "SwiftUI",
                                    stackVersion: "26.0", compatibility: status)
            let page = DisplayProbe.page(cards, filter: manual, pageIndex: 0, pageSize: 48)
            try check(page.totalMatches == 1 && page.rows.map { $0.item.id } == [expected],
                      "version/status: \(status)")
        }
        let revisionPage = DisplayProbe.page(cards, filter: UserFilter(technology: "SwiftUI", guideVersion: "guide-2"),
                                              pageIndex: 0, pageSize: 48)
        try check(revisionPage.totalMatches == 2 && revisionPage.rows.map { $0.item.id } == ["mac-wrap-stable", "ios-wrap-stable"],
                  "manual guide version differs from stack version")
        try check(cards[0].item.sourceRepo == "fixture-only/reference" && cards[0].author == "Fictional author",
                  "fictional source and attribution retained")
        try check(cards[0].editedAt != cards[0].checkedAt, "edit date != evidence date")
        try check(cards[2].item.version == "guide-3" && cards[2].compatibility(with: "26.0") == .unknown,
                  "new guide version must not yield confirmation")
        for (rendering, id) in [(Rendering.staticPage, "web-doc-static"), (.scriptRendered, "web-doc-dynamic")] {
            let page = DisplayProbe.page(cards, filter: UserFilter(text: "Long text layout", platform: "Browser",
                                                                  technology: "HTML", rendering: rendering),
                                         pageIndex: 0, pageSize: 48)
            try check(page.totalMatches == 1 && page.rows.map { $0.item.id } == [id],
                      "explicit browser content kind fixture")
        }
        // Sampled pages keep stable display order without duplicate rows.
        let pageSize = 48
        var visitedIDs: [String] = []
        // Validate first/middle/last and beyond-end page boundaries against independent array slices.
        for pageIndex in [0, 1, rows / pageSize / 2, (rows - 1) / pageSize, (rows - 1) / pageSize + 1] {
            let page = DisplayProbe.page(cards, filter: UserFilter(), pageIndex: pageIndex, pageSize: pageSize)
            let start = min(pageIndex * pageSize, items.count)
            let expected = items[start..<min(start + pageSize, items.count)].map(\.id)
            let actual = page.rows.map { $0.item.id }
            try check(page.totalMatches == rows && actual == expected, "manual page \(pageIndex)")
            visitedIDs.append(contentsOf: actual)
        }
        try check(Set(visitedIDs).count == visitedIDs.count, "sample pages share rows")
        print("rows=\(rows) checks=fixture_identity,existing_fields,version_status,content_kind,page_boundaries PASS")
        try report(rows: rows, label: "existing-text-match", expected: swiftIDs.count) {
            AgentResourceLibraryLogic.filterSkills(items, query: "SwiftUI").count
        }
        try report(rows: rows, label: "existing-text-no-match", expected: 0) {
            AgentResourceLibraryLogic.filterSkills(items, query: "not-a-fixture-card").count
        }
        let selected = UserFilter(text: "Long code line", platform: "macOS", technology: "SwiftUI",
                                  stackVersion: "26.0", compatibility: .compatible)
        try report(rows: rows, label: "reference-manual-filter-page", expected: 1) {
            DisplayProbe.page(cards, filter: selected, pageIndex: 0, pageSize: 48).rows.count
        }
        try report(rows: rows, label: "reference-manual-unfiltered-page", expected: 48) {
            DisplayProbe.page(cards, filter: UserFilter(), pageIndex: 0, pageSize: 48).rows.count
        }
    }

    private static func report(rows: Int, label: String, expected: Int, operation: () -> Int) throws {
        var elapsed: [Double] = []
        try check(operation() == expected, "warm-up: \(label)")
        for _ in 0..<15 {
            let start = ContinuousClock.now
            let count = operation()
            let time = start.duration(to: .now)
            try check(count == expected, "sample: \(label)")
            let parts = time.components
            elapsed.append(Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15)
        }
        let raw = elapsed.map { String(format: "%.3f", $0) }.joined(separator: ",")
        print("rows=\(rows) operation=\(label) samples_ms=\(raw)")
        elapsed.sort()
        let formatted = [elapsed[0], elapsed[7], elapsed[14]].map { String(format: "%.3f", $0) }
        print("rows=\(rows) operation=\(label) samples=15 expected=\(expected) min_ms=\(formatted[0]) median_ms=\(formatted[1]) max_ms=\(formatted[2])")
    }
}
