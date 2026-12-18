import Foundation

import MyCoderCore
import MyCoderStorage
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
