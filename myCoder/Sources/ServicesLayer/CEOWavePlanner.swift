import Foundation

import MyCoderCore
import MyCoderStorage
/// Планирование волн снизу вверх: сначала листья, потом родители.
package enum CEOWavePlanner {
    /// Строит волны по дереву модулей.
    ///
    /// - Input: план с объявленными детьми.
    /// - Output: массив волн; в каждой — ID модулей без зависимостей друг от друга.
    /// - What: повторяет правило референса — сначала листья с контрактом родителя,
    ///   затем интеграция; цикл не зависает, остатки уходят последней волной.
    /// - Dependencies:Foundation, `CEOModel`.
    ///   Дубли ID (их ловит валидатор как DUPLICATE_ID) не роняют планировщик:
    ///   учитывается первое вхождение.
    package static func waves(for plan: CEOPlan) -> [[String]] {
        let modules = plan.uniqueModules
        var placed = Set<String>()
        var result: [[String]] = []
        let knownIDs = Set(modules.map(\.id))

        while placed.count < knownIDs.count {
            let wave = modules
                .filter { !placed.contains($0.id) }
                .filter { module in
                    module.childIDs.allSatisfy { child in
                        !knownIDs.contains(child) || placed.contains(child)
                    }
                }
                .map(\.id)
            if wave.isEmpty {
                let remaining = modules.map(\.id).filter { !placed.contains($0) }
                if remaining.isEmpty { break }
                result.append(remaining)
                break
            }
            result.append(wave)
            wave.forEach { placed.insert($0) }
        }
        return result
    }
}
