import Foundation

import MyCoderCore
import MyCoderStorage
/// The state backing the composer's model popover. Each new presentation
/// starts with groups and families closed, regardless of how it was dismissed.
package struct ModelDropdownPresentationState {
    package var isPresented = false {
        didSet {
            if isPresented && !oldValue {
                expandedGroups.removeAll()
                expandedFamilies.removeAll()
            }
        }
    }
    package private(set) var expandedGroups: Set<String> = []
    package private(set) var expandedFamilies: Set<String> = []

    /// - Input: нет.
    /// - Output: закрытый список с пустыми состояниями раскрытия.
    /// - What: создаёт начальное состояние для экземпляра меню.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: ключ группы.
    /// - Output: новое состояние раскрытия группы.
    /// - What: переключает раскрытие категории, сохраняя состояние её семейств.
    /// - Dependencies: `expandedGroups`.
    package mutating func toggleGroup(_ key: String) {
        if expandedGroups.remove(key) == nil {
            expandedGroups.insert(key)
        }
    }

    /// - Input: ключ семейства.
    /// - Output: новое состояние раскрытия семейства.
    /// - What: переключает раскрытие семейства внутри категории.
    /// - Dependencies: `expandedFamilies`.
    package mutating func toggleFamily(_ key: String) {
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
