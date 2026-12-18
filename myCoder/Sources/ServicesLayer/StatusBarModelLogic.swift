import Foundation

import MyCoderCore
import MyCoderStorage
package enum StatusBarModelLogic {
    /// - Input: `selectedModel` — выбранная модель; `effectiveModel` — фактическая.
    /// - Output: непустая модель для строки статуса или nil.
    /// - What: приоритет у фактической модели; пробелы по краям отбрасываются.
    /// - Dependencies: нет.
    package static func displayModel(selectedModel: String, effectiveModel: String) -> String? {
        let effective = effectiveModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !effective.isEmpty { return effective }
        let selected = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return selected.isEmpty ? nil : selected
    }
}
