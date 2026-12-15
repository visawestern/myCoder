import Foundation

import MyCoderCore
import MyCoderStorage
/// Производные цели CEO: по одной на модуль плюс интеграционная цель.
package enum CEOGoalDeriver {
    /// Строит список целей в порядке волн (снизу вверх).
    ///
    /// - Input: план модулей.
    /// - Output: цели с id, заголовком и привязкой к модулю.
    /// - What: цель модуля считается выполненной только после принятия модуля,
    ///   финальная цель — после приёмки всех модулей заказчиком.
    /// - Dependencies:`CEOWavePlanner`, `CEOModel`.
    package static func goals(for plan: CEOPlan) -> [CEOGoal] {
        let ordered = CEOWavePlanner.waves(for: plan).flatMap { $0 }
        let byID = Dictionary(plan.uniqueModules.map { ($0.id, $0) },
                              uniquingKeysWith: { first, _ in first })
        var result = ordered.compactMap { id -> CEOGoal? in
            guard let module = byID[id] else { return nil }
            return CEOGoal(id: "GOAL-\(module.id)",
                           title: "Complete \(module.id): \(module.title)",
                           moduleID: module.id)
        }
        result.append(CEOGoal(id: "INTEGRATION",
                              title: "Accept the integrated product stage",
                              moduleID: nil))
        return result
    }
}

/// Единственный критерий завершения всего проекта.
package enum CEOCompletion {
    /// Проверяет, что все модули приняты, критики пусты, доказательства PASS.
    ///
    /// - Input: план, статусы, открытые критики и доказательства по модулям.
    /// - Output: true только если проект полностью выполнен.
    /// - What: не доверяет самоотчёту — требует бинарные доказательства.
    /// - Dependencies:`CEOModel`.
    package static func isComplete(plan: CEOPlan,
                           statuses: [String: CEOModuleStatus],
                           critiques: [String: [String]],
                           evidence: [String: CEOEvidence]) -> Bool {
        guard plan.modules.count > 0 else { return false }
        return plan.modules.allSatisfy { module in
            guard statuses[module.id] == .accepted,
                  (critiques[module.id] ?? []).isEmpty,
                  let proof = evidence[module.id] else { return false }
            guard proof.testResult.uppercased() == "PASS" else { return false }
            let allCriteriaPassed = module.acceptanceCriteria.allSatisfy {
                proof.criteria[$0] == true
            }
            return allCriteriaPassed
        }
    }
}
