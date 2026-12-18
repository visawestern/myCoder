import Foundation

import MyCoderCore
import MyCoderStorage
package enum SessionGoalPersistenceLogic {
    /// - Input: `raw`.
    /// - Output: trimmed-цель или nil для пустой.
    /// - What: нормализует сохранённую цель.
    /// - Dependencies: нет.
    package static func normalizedGoal(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// - Input: цель из проекта и legacy-цель.
    /// - Output: первая непустая после нормализации или nil.
    /// - What: приоритет у проектной цели.
    /// - Dependencies: `normalizedGoal`.
    package static func effectiveGoal(projectStoredGoal: String?, legacyStoredGoal: String?) -> String? {
        if let project = projectStoredGoal.flatMap(normalizedGoal) {
            return project
        }
        return legacyStoredGoal.flatMap(normalizedGoal)
    }
}
