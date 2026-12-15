import Foundation

import MyCoderCore
import MyCoderStorage
package enum LocalModelSelectionLogic {
    package static func isSelected(
        _ model: String,
        selectedProviderID: String,
        activeProviderID: String,
        selectedModel: String?
    ) -> Bool {
        selectedProviderID == activeProviderID && selectedModel == model
    }

    package static func modelAfterTap(
        _ model: String,
        catalog: [String],
        current: String?
    ) -> String? {
        catalog.contains(model) ? model : current
    }

    package static func shouldSwitchProvider(activeProviderID: String, tappedProviderID: String) -> Bool {
        activeProviderID != tappedProviderID
    }
}
