import Foundation

import MyCoderCore
import MyCoderStorage
/// The composer's model popover keeps per-provider search drafts in memory.
/// Opening resets manual disclosure before revealing the current selection.
package struct ModelDropdownPresentationState {
    package var isPresented = false {
        didSet {
            if isPresented != oldValue { actionRevision &+= 1 }
            if isPresented && !oldValue {
                expandedGroups.removeAll()
                expandedFamilies.removeAll()
            }
        }
    }
    package private(set) var expandedGroups: Set<String> = []
    package private(set) var expandedFamilies: Set<String> = []
    package private(set) var scrollRevision: UInt64 = 0
    package private(set) var actionRevision: UInt64 = 0
    private var queryByProvider: [Data: String] = [:]

    package enum ScrollTarget: Equatable {
        case selected(String)
        case first(String)
    }

    /// The model and provider bytes displayed in one open-list revision.
    /// This is a presentation receipt only, not permission to invoke a model.
    package struct RowReceipt: Equatable {
        fileprivate let providerUTF8: Data
        fileprivate let modelUTF8: Data
        fileprivate let revision: UInt64
    }

    /// - Input: Provider and model IDs in the flat list's render snapshot.
    /// - Output: A receipt for one open-list revision, or nil.
    /// - What: Captures the displayed IDs without resolving or changing a model.
    /// - Dependencies: Byte-exact identity and the current action revision.
    package func rowReceipt(providerID: String, modelID: String) -> RowReceipt? {
        guard isPresented, !providerID.isEmpty, !modelID.isEmpty else { return nil }
        return RowReceipt(providerUTF8: Data(providerID.utf8), modelUTF8: Data(modelID.utf8),
                          revision: actionRevision)
    }

    /// - Input: Captured row receipt, current provider and disclosed flat rows.
    /// - Output: True only while that exact row is still current and visible.
    /// - What: Refuses stale selection or internal-model toggles without granting access.
    /// - Dependencies: Open-list revision and literal provider/model bytes.
    package func permitsRowAction(_ receipt: RowReceipt, providerID: String, rows: [ModelDropdownItem]) -> Bool {
        guard isPresented, receipt.revision == actionRevision,
              receipt.providerUTF8.elementsEqual(providerID.utf8) else { return false }
        return rows.contains { row in
            guard case .model(let modelID) = row else { return false }
            return receipt.modelUTF8.elementsEqual(modelID.utf8)
        }
    }

    /// - Input: нет.
    /// - Output: закрытый список с пустыми состояниями раскрытия.
    /// - What: создаёт начальное состояние для экземпляра меню.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: Current provider ID.
    /// - Output: Its search draft, or an empty filter.
    /// - What: Prevent one provider's filter from hiding another provider's models.
    /// - Dependencies: Byte-exact provider identity.
    package func query(for providerID: String) -> String {
        queryByProvider[Data(providerID.utf8)] ?? ""
    }

    /// - Input: Edited query, current provider, selected model and inventory.
    /// - Output: Updated draft and matching disclosure state.
    /// - What: Retain the draft for selection/reopening; clearing restores selection.
    /// - Dependencies: refreshDisclosure.
    package mutating func setQuery(_ value: String, providerID: String, selected: String, models: [String]) {
        guard !providerID.isEmpty, query(for: providerID) != value else { return }
        let key = Data(providerID.utf8)
        queryByProvider[key] = value.isEmpty ? nil : value
        refreshDisclosure(models: models, providerID: providerID, selected: selected)
    }

    /// - Input: Provider inventory, provider ID and exact selected model.
    /// - Output: Fresh disclosed groups/families and a new programmatic scroll revision.
    /// - What: Reveal the current model on open or every matching family during search.
    /// - Dependencies: matching, ModelGroupingLogic.
    package mutating func refreshDisclosure(models: [String], providerID: String, selected: String) {
        guard isPresented else { return }
        expandedGroups.removeAll()
        expandedFamilies.removeAll()
        scrollRevision &+= 1
        actionRevision &+= 1
        guard !providerID.isEmpty else { return }
        let search = query(for: providerID)
        let filtering = search.contains { !$0.isWhitespace }
        let visible = filtering ? Self.matching(models, query: search) : models
        for model in visible where filtering || (!selected.isEmpty && model == selected) {
            let prefix = ModelGroupingLogic.splitModelID(model).prefix
            expandedGroups.insert(ModelGroupingLogic.groupKey(prefix: prefix, providerID: providerID))
            expandedFamilies.insert(ModelGroupingLogic.familyGroupKey(
                prefix: prefix, family: ModelGroupingLogic.familyKey(for: model), providerID: providerID))
        }
    }

    /// - Input: Actual flattened rows and current model ID.
    /// - Output: An existing selected-row or first-row anchor, or no target.
    /// - What: Never scroll to a filtered-out or collapsed model.
    /// - Dependencies: ModelDropdownItem.
    package static func scrollTarget(in rows: [ModelDropdownItem], selected: String) -> ScrollTarget? {
        let item = ModelDropdownItem.model(selected)
        if !selected.isEmpty, rows.contains(item) { return .selected(item.id) }
        return rows.first.map { .first($0.id) }
    }

    /// - Input: Provider inventory and last search.
    /// - Output: Matching identifiers in provider order.
    /// - What: Match words in the vendor, model name and variant.
    /// - Dependencies: Foundation string comparison.
    package static func matching(_ models: [String], query: String) -> [String] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return models }
        return models.filter { id in terms.allSatisfy { id.localizedCaseInsensitiveContains($0) } }
    }

    /// - Input: ключ группы.
    /// - Output: новое состояние раскрытия группы.
    /// - What: переключает раскрытие категории, сохраняя состояние её семейств.
    /// - Dependencies: `expandedGroups`.
    package mutating func toggleGroup(_ key: String) {
        actionRevision &+= 1
        if expandedGroups.remove(key) == nil {
            expandedGroups.insert(key)
        }
    }

    /// - Input: ключ семейства.
    /// - Output: новое состояние раскрытия семейства.
    /// - What: переключает раскрытие семейства внутри категории.
    /// - Dependencies: `expandedFamilies`.
    package mutating func toggleFamily(_ key: String) {
        actionRevision &+= 1
        if expandedFamilies.remove(key) == nil {
            expandedFamilies.insert(key)
        }
    }
}

/// Pure flattening logic for the composer model dropdown.
///
/// The dropdown renders ONE `LazyVStack` over this flat array. A nested stack
/// per group previously materialised every row of a group at once, freezing the
/// composer for ~15 s on catalogs with one large prefix (user report 2026-12-01).
///
/// Two disclosure levels, both closed by default (owner directive 2026-12-03):
/// provider-prefix category → model family (the same family grouping as the
/// Providers → Models settings column) → model row. A flat array keeps every
/// line independently lazy at any depth.
package enum ModelDropdownItemsLogic {
    /// - Input: группы моделей, id провайдера, раскрытые группы и семейства.
    /// - Output: плоский список элементов дропдауна с заголовками групп.
    /// - What: разворачивает группы в элементы, учитывая раскрытие.
    /// - Dependencies: `ModelGroupingLogic.groupKey`, `ModelDropdownItem`.
    package static func items(
        groups: [(prefix: String?, models: [String])],
        providerID: String,
        expandedGroups: Set<String>,
        expandedFamilies: Set<String>
    ) -> [ModelDropdownItem] {
        var items: [ModelDropdownItem] = []
        items.reserveCapacity(groups.reduce(0) { $0 + $1.models.count + 2 })
        for group in groups {
            let groupKey = ModelGroupingLogic.groupKey(
                prefix: group.prefix,
                providerID: providerID
            )
            items.append(.groupHeader(
                key: groupKey,
                prefix: group.prefix,
                count: group.models.count
            ))
            guard expandedGroups.contains(groupKey) else { continue }

            for family in ModelGroupingLogic.groupedByFamily(group.models) {
                let familyKey = ModelGroupingLogic.familyGroupKey(
                    prefix: group.prefix,
                    family: family.family,
                    providerID: providerID
                )
                items.append(.familyHeader(
                    key: familyKey,
                    family: family.family,
                    count: family.models.count
                ))
                guard expandedFamilies.contains(familyKey) else { continue }
                items.append(contentsOf: family.models.map { .model($0) })
            }
        }
        return items
    }
}
