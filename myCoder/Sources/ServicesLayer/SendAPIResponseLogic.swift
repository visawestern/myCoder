import Foundation

import MyCoderCore
import MyCoderStorage
package enum SendAPIResponseLogic {
    /// - Input: `selectedModel` — выбранная модель; `effectiveModel` — фактическая.
    /// - Output: подпись модели для ответа API; пустая строка, если показать нечего.
    /// - What: делегирует выбор подписи `ModelSelectionPresentationLogic`.
    /// - Dependencies: `ModelSelectionPresentationLogic`.
    package static func modelID(selectedModel: String, effectiveModel: String) -> String {
        ModelSelectionPresentationLogic.displayModel(
            selectedModel: selectedModel,
            effectiveModel: effectiveModel
        ) ?? ""
    }
}
