import Foundation

/// Чистая логика панели маршрутизации (S12, owner 2026-12-12).
///
/// Зачем: в цепочке и строках ролей печатался сырой UUID провайдера
/// («7DC717F1-…/qwen/qwen4-35b-a3b»), а ярлык «Маршруты: 0» считал только
/// явные назначения ролей, хотя все роли цепочки уже получали модель через
/// основной выбор. Здесь имя провайдера и счётчик считаются без SwiftUI.
///
/// Вход: id провайдеров, их имена, конфигурация маршрутов, роли цепочки.
/// Выход: подписи и числа для панели и ярлыка.
/// Зависимости: `ModelRouteResolver`, `ModelAssignment`.
package enum ModelRoutingPanelLogic {
    /// Группа моделей одного провайдера в списке выбора.
    package struct CatalogGroup: Identifiable, Equatable {
        package let providerID: String
        package let models: [String]
        package var id: String { providerID }

        package init(providerID: String, models: [String]) {
            self.providerID = providerID
            self.models = models
        }
    }

    /// - Input: id провайдера и карта id → имя.
    /// - Output: имя провайдера; без имени — короткий id (UUID — 8 символов).
    /// - What: человекочитаемое имя вместо UUID.
    /// - Dependencies: нет.
    package static func providerName(_ providerID: String, names: [String: String]) -> String {
        if let name = names[providerID]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if UUID(uuidString: providerID) != nil {
            return String(providerID.prefix(8))
        }
        return providerID
    }

    /// - Input: назначение роли и карта имён провайдеров.
    /// - Output: «Провайдер · модель» или пустая строка для неполного назначения.
    /// - What: подпись назначения для цепочки, строки роли и журнала.
    /// - Dependencies: `providerName`.
    package static func assignmentLabel(_ assignment: ModelAssignment, names: [String: String]) -> String {
        guard assignment.isComplete else { return "" }
        return "\(providerName(assignment.providerID, names: names)) · \(assignment.modelID)"
    }

    /// - Input: конфигурация, основное назначение, роли цепочки хода.
    /// - Output: сколько ролей цепочки получат полную модель.
    /// - What: роль без своего назначения берёт основную модель, поэтому
    ///   она тоже готова; считаются только роли этой цепочки.
    /// - Dependencies: `ModelRouteResolver`.
    package static func readyRoleCount(configuration: ModelRoutingConfiguration,
                               primary: ModelAssignment,
                               roles: [ModelRole]) -> Int {
        let resolver = ModelRouteResolver(configuration: configuration, primary: primary)
        return roles.filter { resolver.assignment(for: $0)?.isComplete == true }.count
    }

    /// - Input: карта провайдер → модели и строка поиска.
    /// - Output: отсортированные по имени провайдеры с подходящими моделями.
    /// - What: фильтр списка моделей в выборе модели роли; пустой поиск —
    ///   всё, иначе совпадение по модели или имени провайдера без регистра.
    /// - Dependencies: `providerName`.
    package static func filteredCatalog(_ available: [String: [String]],
                                names: [String: String],
                                query: String) -> [CatalogGroup] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ordered = available.keys.sorted {
            providerName($0, names: names).localizedCaseInsensitiveCompare(providerName($1, names: names))
                == .orderedAscending
        }
        return ordered.compactMap { id in
            let models = available[id] ?? []
            guard !needle.isEmpty else { return models.isEmpty ? nil : CatalogGroup(providerID: id, models: models) }
            let providerHit = providerName(id, names: names).lowercased().contains(needle)
            let hits = providerHit ? models : models.filter { $0.lowercased().contains(needle) }
            return hits.isEmpty ? nil : CatalogGroup(providerID: id, models: hits)
        }
    }
}
