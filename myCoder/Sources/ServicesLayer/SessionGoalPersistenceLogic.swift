import Foundation

import MyCoderCore
import MyCoderStorage
package enum SessionGoalPersistenceLogic {
    package static func normalizedGoal(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    package static func effectiveGoal(projectStoredGoal: String?, legacyStoredGoal: String?) -> String? {
        if let project = projectStoredGoal.flatMap(normalizedGoal) {
            return project
        }
        return legacyStoredGoal.flatMap(normalizedGoal)
    }
}
