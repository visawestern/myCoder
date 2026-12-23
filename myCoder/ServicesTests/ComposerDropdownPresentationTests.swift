import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@Suite("Composer dropdown presentation")
struct ComposerDropdownPresentationTests {
    @Test("Every bottom selector applies the shared 20-character label limit")
    func bottomSelectorsUseSharedLimit() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/InputControls.swift")

        #expect(source.contains("Text(ComposerSelectorLabelLogic.truncate(appState.accessLevel.displayName))"))
        #expect(source.contains("Text(ComposerSelectorLabelLogic.truncate(appState.agentMode.displayName))"))
        #expect(source.contains("Text(ComposerSelectorLabelLogic.truncate(selectedName))"))
        #expect(source.contains("ComposerSelectorLabelLogic.truncate(appState.selectedVariant"))
    }

    @Test("Model dropdown renders one flat lazy list instead of a nested stack per group")
    func modelDropdownIsFlatAndLazy() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ModelPickerDropdown.swift")

        #expect(source.contains("LazyVStack(alignment: .leading, spacing: 2)"))
        #expect(source.contains("ForEach(dropdownItems)"))
        #expect(!source.contains("ForEach(groups.indices"))
        #expect(!source.contains("LazyVStack(spacing: 2)"))

        let row = source.components(separatedBy: "private func modelRow").dropFirst().first ?? ""
        #expect(!row.isEmpty)
        #expect(!row.contains(".lineLimit(1)"))
        // The label's behavior is covered by native ModelPickerRowNameLayoutTests.
        #expect(row.contains("ModelPickerRowName("))
        #expect(row.contains("name: ModelGroupingLogic.splitModelID(modelID).name"))
    }
}

@Suite("Model dropdown item flattening")
struct ModelDropdownItemsLogicTests {
    private let groups: [(prefix: String?, models: [String])] = [
        ("oc", ["oc/gpt-4", "oc/gpt-4-mini", "oc/gpt-5", "oc/claude-3"])
    ]

    private var groupKey: String {
        ModelGroupingLogic.groupKey(prefix: "oc", providerID: "p")
    }

    private func familyKey(_ family: String) -> String {
        ModelGroupingLogic.familyGroupKey(prefix: "oc", family: family, providerID: "p")
    }

    @Test("По умолчанию видны только родительские категории")
    func defaultShowsOnlyParentCategories() {
        let items = ModelDropdownItemsLogic.items(
            groups: groups,
            providerID: "p",
            expandedGroups: [],
            expandedFamilies: []
        )

        #expect(items == [
            .groupHeader(key: groupKey, prefix: "oc", count: 4)
        ])
    }

    @Test("Раскрытая родительская категория показывает семейства, но не модели")
    func expandedParentShowsCollapsedFamilies() {
        let items = ModelDropdownItemsLogic.items(
            groups: groups,
            providerID: "p",
            expandedGroups: [groupKey],
            expandedFamilies: []
        )

        #expect(items == [
            .groupHeader(key: groupKey, prefix: "oc", count: 4),
            .familyHeader(key: familyKey("gpt"), family: "gpt", count: 3),
            .familyHeader(key: familyKey("claude"), family: "claude", count: 1)
        ])
    }

    @Test("Раскрытое семейство показывает только свои модели")
    func expandedFamilyShowsItsModels() {
        let items = ModelDropdownItemsLogic.items(
            groups: groups,
            providerID: "p",
            expandedGroups: [groupKey],
            expandedFamilies: [familyKey("gpt")]
        )

        #expect(items == [
            .groupHeader(key: groupKey, prefix: "oc", count: 4),
            .familyHeader(key: familyKey("gpt"), family: "gpt", count: 3),
            .model("oc/gpt-4"),
            .model("oc/gpt-4-mini"),
            .model("oc/gpt-5"),
            .familyHeader(key: familyKey("claude"), family: "claude", count: 1)
        ])
    }

    @Test("Повторное открытие меню сворачивает категории и семейства")
    func reopeningResetsDisclosures() {
        var presentation = ModelDropdownPresentationState()
        func rows() -> [ModelDropdownItem] {
            ModelDropdownItemsLogic.items(
                groups: groups, providerID: "p",
                expandedGroups: presentation.expandedGroups,
                expandedFamilies: presentation.expandedFamilies
            )
        }
        let parent = ModelDropdownItem.groupHeader(key: groupKey, prefix: "oc", count: 4)
        let gptHeader = ModelDropdownItem.familyHeader(key: familyKey("gpt"), family: "gpt", count: 3)
        let claudeHeader = ModelDropdownItem.familyHeader(
            key: familyKey("claude"), family: "claude", count: 1
        )

        presentation.isPresented.toggle()
        #expect(rows() == [parent])
        presentation.toggleGroup(groupKey)
        presentation.toggleFamily(familyKey("gpt"))
        #expect(rows().contains(.model("oc/gpt-4")))
        presentation.isPresented = true
        #expect(rows().contains(.model("oc/gpt-4")))

        // Dismissal through the popover binding followed by the button reopening it.
        presentation.isPresented = false
        presentation.isPresented.toggle()
        #expect(rows() == [parent])
        presentation.toggleGroup(groupKey)
        #expect(rows() == [parent, gptHeader, claudeHeader])
    }

    @Test("Идентификаторы заголовков и моделей не пересекаются")
    func idsAreUnique() {
        let items = ModelDropdownItemsLogic.items(
            groups: [(nil, ["header::p::__all__", "plain"])],
            providerID: "p",
            expandedGroups: [ModelGroupingLogic.groupKey(prefix: nil, providerID: "p")],
            expandedFamilies: [
                ModelGroupingLogic.familyGroupKey(
                    prefix: nil,
                    family: ModelGroupingLogic.familyKey(for: "header::p::__all__"),
                    providerID: "p"
                ),
                ModelGroupingLogic.familyGroupKey(
                    prefix: nil,
                    family: ModelGroupingLogic.familyKey(for: "plain"),
                    providerID: "p"
                )
            ]
        )

        #expect(Set(items.map(\.id)).count == items.count)
        #expect(items[0].id != items[1].id)
    }
}
