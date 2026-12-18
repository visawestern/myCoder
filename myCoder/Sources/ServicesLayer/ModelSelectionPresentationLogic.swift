import Foundation

import MyCoderCore
import MyCoderStorage
package enum ModelSelectionPresentationLogic {
    /// - Input: выбранная и фактическая модель.
    /// - Output: непустая фактическая, иначе trimmed-выбранная, иначе nil.
    /// - What: единый id модели для параметров.
    /// - Dependencies: нет.
    package static func parameterModelID(selectedModel: String, effectiveModel: String) -> String? {
        let effective = effectiveModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !effective.isEmpty { return effective }
        let selected = selectedModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return selected.isEmpty ? nil : selected
    }

    /// - Input: выбранная и фактическая модель.
    /// - Output: подпись модели или nil.
    /// - What: делегирует `parameterModelID`.
    /// - Dependencies: `parameterModelID`.
    package static func displayModel(selectedModel: String, effectiveModel: String) -> String? {
        parameterModelID(selectedModel: selectedModel, effectiveModel: effectiveModel)
    }

    /// - Input: кандидат и модели.
    /// - Output: true, если кандидат совпал с параметрическим id.
    /// - What: сравнивает с `parameterModelID`.
    /// - Dependencies: `parameterModelID`.
    package static func isSelected(candidate: String, selectedModel: String, effectiveModel: String) -> Bool {
        candidate == parameterModelID(selectedModel: selectedModel, effectiveModel: effectiveModel)
    }

    /// - Input: выбранная и фактическая модель.
    /// - Output: true, если есть id для параметров.
    /// - What: проверяет `parameterModelID` на nil.
    /// - Dependencies: `parameterModelID`.
    package static func shouldShowParameters(selectedModel: String, effectiveModel: String) -> Bool {
        parameterModelID(selectedModel: selectedModel, effectiveModel: effectiveModel) != nil
    }
}
