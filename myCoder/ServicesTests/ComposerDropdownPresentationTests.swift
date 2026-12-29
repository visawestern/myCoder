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
        let modelPicker = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ModelPickerDropdown.swift")
        #expect(modelPicker.contains("Text(ComposerSelectorLabelLogic.truncateModel(displayName"))
        let longName = "OpenRouter-model-with-a-long-display-name"
        #expect(ComposerSelectorLabelLogic.truncate(longName).count == 20)
        #expect(ComposerSelectorLabelLogic.truncateModel(longName) == ComposerSelectorLabelLogic.truncate(longName))
    }

    @Test("Model dropdown renders one flat lazy list instead of a nested stack per group")
    func modelDropdownIsFlatAndLazy() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/ModelPickerDropdown.swift")

        #expect(source.contains("LazyVStack(alignment: .leading, spacing: 2)"))
        #expect(source.contains("let rows = dropdownItems"))
        #expect(source.contains("ForEach(rows)"))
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

@Suite("Model chooser search and scroll")
struct ModelDropdownSearchTests {
    @Test("Open reveals the selected branch; filtering and clear target only displayed rows")
    func selectedModelAndSearchDisclosure() throws {
        let selected = "oc/gpt-4"
        let models = ["aa/foo", selected, "oc/mistral"]
        var state = ModelDropdownPresentationState()
        state.isPresented = true
        state.refreshDisclosure(models: models, providerID: "x", selected: selected)

        var rows = dropdownRows(state, models: models, providerID: "x")
        #expect(rows.contains(.model(selected)))
        #expect(!rows.contains(.model("aa/foo")))
        #expect(ModelDropdownPresentationState.scrollTarget(in: rows, selected: selected)
            == .selected(ModelDropdownItem.model(selected).id))

        state.setQuery("  OC MiStRaL  ", providerID: "x", selected: selected, models: models)
        rows = dropdownRows(state, models: models, providerID: "x")
        #expect(rows.contains(.model("oc/mistral")))
        #expect(!rows.contains(.model(selected)))
        let firstID = try #require(rows.first?.id)
        #expect(ModelDropdownPresentationState.scrollTarget(in: rows, selected: selected) == .first(firstID))

        state.setQuery("missing", providerID: "x", selected: selected, models: models)
        rows = dropdownRows(state, models: models, providerID: "x")
        #expect(rows.isEmpty)
        #expect(ModelDropdownPresentationState.scrollTarget(in: rows, selected: selected) == nil)
        state.setQuery("", providerID: "x", selected: selected, models: models)
        #expect(state.query(for: "x").isEmpty)
        #expect(dropdownRows(state, models: models, providerID: "x").contains(.model(selected)))
    }

    @Test("Selection dismissal preserves the draft; provider switches invalidate even identical inventories")
    func reopenAndSwitchProvider() {
        let models = ["vendor/alpha", "vendor/beta"]
        var state = ModelDropdownPresentationState()
        state.isPresented = true
        state.setQuery("beta", providerID: "a", selected: "vendor/alpha", models: models)
        state.isPresented = false
        state.isPresented = true
        state.refreshDisclosure(models: models, providerID: "a", selected: "vendor/beta")
        #expect(state.query(for: "a") == "beta")
        #expect(dropdownRows(state, models: models, providerID: "a").contains(.model("vendor/beta")))
        let openingRevision = state.scrollRevision

        state.refreshDisclosure(models: models, providerID: "b", selected: "vendor/alpha")
        #expect(state.query(for: "b").isEmpty)
        #expect(state.scrollRevision != openingRevision)
        #expect(dropdownRows(state, models: models, providerID: "b").contains(.model("vendor/alpha")))
        #expect(!dropdownRows(state, models: models, providerID: "a").contains(.model("vendor/beta")))
        state.setQuery("alpha", providerID: "b", selected: "vendor/alpha", models: models)

        state.refreshDisclosure(models: [], providerID: "empty", selected: "")
        #expect(state.expandedGroups.isEmpty && state.expandedFamilies.isEmpty)
        #expect(state.query(for: "empty").isEmpty)
        state.refreshDisclosure(models: models, providerID: "a", selected: "vendor/beta")
        #expect(state.query(for: "a") == "beta")
        #expect(state.query(for: "b") == "alpha")
        #expect(dropdownRows(state, models: models, providerID: "a").contains(.model("vendor/beta")))
    }

    @Test("Row receipts deny closed, filtered, collapsed and returned-provider visits")
    func staleRowReceipt() throws {
        let models = ["vendor/alpha", "vendor/beta"]
        let selected = models[0]
        let rows: [ModelDropdownItem] = [.model(selected)]
        var state = ModelDropdownPresentationState()
        #expect(state.rowReceipt(providerID: "a", modelID: selected) == nil)
        state.isPresented = true
        state.refreshDisclosure(models: models, providerID: "a", selected: selected)
        let original = try #require(state.rowReceipt(providerID: "a", modelID: selected))
        #expect(state.permitsRowAction(original, providerID: "a", rows: rows))
        #expect(!state.permitsRowAction(original, providerID: "b", rows: rows))
        state.toggleGroup(ModelGroupingLogic.groupKey(prefix: "vendor", providerID: "a"))
        #expect(!state.permitsRowAction(original, providerID: "a",
            rows: dropdownRows(state, models: models, providerID: "a")))

        state.setQuery("beta", providerID: "a", selected: selected, models: models)
        #expect(!state.permitsRowAction(original, providerID: "a", rows: rows))
        state.setQuery("", providerID: "a", selected: selected, models: models)
        let beforeSwitch = try #require(state.rowReceipt(providerID: "a", modelID: selected))
        #expect(state.permitsRowAction(beforeSwitch, providerID: "a", rows: rows))
        state.refreshDisclosure(models: models, providerID: "b", selected: selected)
        state.refreshDisclosure(models: models, providerID: "a", selected: selected)
        #expect(!state.permitsRowAction(beforeSwitch, providerID: "a", rows: rows))
        let beforeClose = try #require(state.rowReceipt(providerID: "a", modelID: selected))
        state.isPresented = false
        #expect(!state.permitsRowAction(beforeClose, providerID: "a", rows: rows))
        state.isPresented = true
        state.refreshDisclosure(models: models, providerID: "a", selected: selected)
        #expect(!state.permitsRowAction(beforeClose, providerID: "a", rows: rows))
        let reopened = try #require(state.rowReceipt(providerID: "a", modelID: selected))
        #expect(state.permitsRowAction(reopened, providerID: "a", rows: rows))
    }

    @Test("Manual disclosure and close/reopen revoke row actions without requesting scroll")
    func disclosureActionRevision() throws {
        let models = ["vendor/alpha"]
        let model = models[0]
        var state = ModelDropdownPresentationState()
        state.isPresented = true
        state.refreshDisclosure(models: models, providerID: "a", selected: model)
        let rows = dropdownRows(state, models: models, providerID: "a")
        let original = try #require(state.rowReceipt(providerID: "a", modelID: model))
        let scroll = state.scrollRevision
        let key = ModelGroupingLogic.groupKey(prefix: "vendor", providerID: "a")
        state.toggleGroup(key)
        state.toggleGroup(key)
        #expect(state.scrollRevision == scroll)
        #expect(dropdownRows(state, models: models, providerID: "a") == rows)
        #expect(!state.permitsRowAction(original, providerID: "a", rows: rows))
        let reexpanded = try #require(state.rowReceipt(providerID: "a", modelID: model))
        #expect(state.permitsRowAction(reexpanded, providerID: "a", rows: rows))
        state.isPresented = false
        state.isPresented = true
        #expect(state.scrollRevision == scroll)
        // Even a late stale view presenting its former row list is refused.
        #expect(!state.permitsRowAction(reexpanded, providerID: "a", rows: rows))
    }

    @Test("Canonically equivalent IDs cannot serve as another row or provider")
    func exactReceiptBytes() throws {
        let provider = "provider-\u{00e9}"
        let model = "vendor/model-\u{00e9}"
        let providerAlias = provider.decomposedStringWithCanonicalMapping
        let modelAlias = model.decomposedStringWithCanonicalMapping
        #expect(provider == providerAlias && !provider.utf8.elementsEqual(providerAlias.utf8))
        #expect(model == modelAlias && !model.utf8.elementsEqual(modelAlias.utf8))
        var state = ModelDropdownPresentationState()
        state.isPresented = true
        state.refreshDisclosure(models: [model], providerID: provider, selected: model)
        let presented = try #require(state.rowReceipt(providerID: provider, modelID: model))
        #expect(state.permitsRowAction(presented, providerID: provider, rows: [.model(model)]))
        #expect(!state.permitsRowAction(presented, providerID: providerAlias, rows: [.model(model)]))
        #expect(!state.permitsRowAction(presented, providerID: provider, rows: [.model(modelAlias)]))
    }

    @Test("Late selection on a long local list refreshes the actual anchor without reopening manually collapsed rows")
    func longInventoryAndManualDisclosure() throws {
        let models = (0..<2_000).map { "openrouter/model-\($0)" } + ["other/selected"]
        var state = ModelDropdownPresentationState()
        state.isPresented = true
        state.refreshDisclosure(models: models, providerID: "x", selected: "openrouter/model-0")
        let oldRevision = state.scrollRevision
        state.refreshDisclosure(models: models, providerID: "x", selected: "other/selected")
        let selected = ModelDropdownItem.model("other/selected")
        #expect(state.scrollRevision != oldRevision)
        var rows = dropdownRows(state, models: models, providerID: "x")
        #expect(ModelDropdownPresentationState.scrollTarget(in: rows, selected: "other/selected") == .selected(selected.id))

        let revision = state.scrollRevision
        state.toggleGroup(ModelGroupingLogic.groupKey(prefix: "other", providerID: "x"))
        #expect(state.scrollRevision == revision)
        rows = dropdownRows(state, models: models, providerID: "x")
        #expect(!rows.contains(selected))
        let firstID = try #require(rows.first?.id)
        #expect(ModelDropdownPresentationState.scrollTarget(in: rows, selected: "other/selected") == .first(firstID))
        #expect(ModelDropdownPresentationState.matching(models, query: " OPENROUTER  model-1999 ") == ["openrouter/model-1999"])
    }

    /// - Input: Search state, original inventory and provider ID.
    /// - Output: The rows consumed by the model chooser's flat list.
    /// - What: Exercise the same matcher, grouping and disclosure as production.
    /// - Dependencies: ModelDropdownPresentationState, ModelDropdownItemsLogic.
    private func dropdownRows(
        _ state: ModelDropdownPresentationState, models: [String], providerID: String
    ) -> [ModelDropdownItem] {
        let matching = ModelDropdownPresentationState.matching(models, query: state.query(for: providerID))
        return ModelDropdownItemsLogic.items(groups: ModelGroupingLogic.groupedModels(matching),
            providerID: providerID, expandedGroups: state.expandedGroups, expandedFamilies: state.expandedFamilies)
    }
}
