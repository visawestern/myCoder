import Foundation

import MyCoderCore
import MyCoderStorage
/// Механическая проверка дерева модулей до начала работы агентов.
package enum CEOPlanValidator {
    /// Проверяет	structural правила референса.
    ///
    /// - Input: план с модулями и связями.
    /// - Output: список нарушений с кодом и ID модуля.
    /// - What: ищет дубли, битые и обратные связи, пустые AC и TEST, SOURCE_REQUIRED.
    /// - Dependencies:Foundation, `CEOModel`.
    package static func validate(_ plan: CEOPlan) -> [CEOPlanIssue] {
        var issues: [CEOPlanIssue] = []
        let ids = plan.modules.map(\.id)
        let unique = Set(ids)
        if unique.count != ids.count {
            issues.append(CEOPlanIssue(code: "DUPLICATE_ID", moduleID: "",
                                       detail: "module ids must be unique"))
        }
        for module in plan.modules {
            for child in module.childIDs {
                guard unique.contains(child) else {
                    issues.append(issue("BROKEN_CHILD", module.id, child))
                    continue
                }
                if child == module.id {
                    issues.append(issue("SELF_DEPENDENCY", module.id, child))
                }
                if child == module.parentID {
                    issues.append(issue("UPWARD_DEPENDENCY", module.id, child))
                }
            }
            if module.acceptanceCriteria.isEmpty {
                issues.append(issue("NO_ACCEPTANCE", module.id, ""))
            }
            if module.standaloneTest.trimmingCharacters(in: .whitespaces).isEmpty {
                issues.append(issue("NO_STANDALONE_TEST", module.id, ""))
            }
            if module.requiresSource && (module.sourceReference?.isEmpty ?? true) {
                issues.append(issue("SOURCE_REQUIRED", module.id, ""))
            }
        }
        return issues
    }

    /// - Input: `code`; `moduleID`; `detail`.
    /// - Output: собранная проблема плана.
    /// - What: короткий конструктор `CEOPlanIssue`.
    /// - Dependencies: `CEOPlanIssue`.
    private static func issue(_ code: String, _ moduleID: String,
                              _ detail: String) -> CEOPlanIssue {
        CEOPlanIssue(code: code, moduleID: moduleID, detail: detail)
    }
}
