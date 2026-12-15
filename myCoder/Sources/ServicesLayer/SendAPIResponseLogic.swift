import Foundation

import MyCoderCore
import MyCoderStorage
package enum SendAPIResponseLogic {
    package static func modelID(selectedModel: String, effectiveModel: String) -> String {
        ModelSelectionPresentationLogic.displayModel(
            selectedModel: selectedModel,
            effectiveModel: effectiveModel
        ) ?? ""
    }
}
