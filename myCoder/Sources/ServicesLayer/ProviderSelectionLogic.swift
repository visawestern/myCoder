import Foundation

import MyCoderCore
import MyCoderStorage
package struct ProviderSelectionResult: Equatable {
    package let providerID: String
    package let modelID: String
    package let variant: String?

    package init(providerID: String, modelID: String, variant: String? = nil) {
        self.providerID = providerID
        self.modelID = modelID
        self.variant = variant
    }
}

package enum ProviderSelectionLogic {
    /// Recomputes model and variant when the user switches provider. Does not change access level or agent mode.
    /// - Input: `providerID` — String, `currentModelID` — String, `currentVariant` — String?, `serverProviders` — [MimoProviderResponse], `customProviders` — [CustomProvider]
    /// - Output: ProviderSelectionResult
    /// - What: Recomputes model and variant when the user switches provider. Does not change access level or agent mode.
    /// - Dependencies: `MimoProviderResponse`, `CustomProvider`, `ProviderSelectionResult`, `ProviderSettingsLogic.models`, `ProviderSettingsLogic.defaultModel`, `ProviderSettingsLogic.normalizedVariant`
    package static func cascade(
        to providerID: String,
        currentModelID: String,
        currentVariant: String?,
        serverProviders: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> ProviderSelectionResult {
        let models = ProviderSettingsLogic.models(
            for: providerID,
            in: serverProviders,
            customProviders: customProviders
        )

        let modelID: String
        if models.contains(currentModelID) {
            modelID = currentModelID
        } else if let defaultModel = ProviderSettingsLogic.defaultModel(
            for: providerID,
            in: serverProviders,
            customProviders: customProviders
        ) {
            modelID = defaultModel
        } else {
            modelID = models.first ?? ""
        }

        let variant = ProviderSettingsLogic.normalizedVariant(
            currentVariant,
            for: modelID,
            in: serverProviders,
            providerID: providerID,
            customProviders: customProviders
        )

        return ProviderSelectionResult(
            providerID: providerID,
            modelID: modelID,
            variant: variant
        )
    }
}
