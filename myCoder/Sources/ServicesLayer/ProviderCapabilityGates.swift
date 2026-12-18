import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProviderCapabilityGates {
    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: true, если меню вариантов доступно.
    /// - What: проверяет наличие вариантов усилий у модели.
    /// - Dependencies: `ProviderSettingsLogic.availableVariants`.
    package static func canShowVariantMenu(
        modelID: String,
        providerID: String?,
        providers: [MimoProviderResponse],
        customProviders: [CustomProvider] = []
    ) -> Bool {
        !ProviderSettingsLogic.availableVariants(
            for: modelID,
            in: providers,
            providerID: providerID,
            customProviders: customProviders
        ).isEmpty
    }

    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: true, если можно выбрать plan-агента.
    /// - What: делегирует `supportsPlanAgent`.
    /// - Dependencies: `ProviderSettingsLogic.supportsPlanAgent`.
    package static func canSelectPlanAgent(
        modelID: String,
        providerID: String?,
        providers: [MimoProviderResponse],
        customProviders: [CustomProvider] = []
    ) -> Bool {
        ProviderSettingsLogic.supportsPlanAgent(
            for: modelID,
            providerID: providerID,
            in: providers,
            customProviders: customProviders
        )
    }

    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: true, если инструменты доступны.
    /// - What: делегирует `supportsToolcall`.
    /// - Dependencies: `ProviderSettingsLogic.supportsToolcall`.
    package static func canUseTools(
        modelID: String,
        providerID: String?,
        providers: [MimoProviderResponse],
        customProviders: [CustomProvider] = []
    ) -> Bool {
        ProviderSettingsLogic.supportsToolcall(
            for: modelID,
            providerID: providerID,
            in: providers,
            customProviders: customProviders
        )
    }

    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: причина недоступности или nil.
    /// - What: локализованное объяснение при выключенном plan-агенте.
    /// - Dependencies: `canSelectPlanAgent`, `L.t`.
    package static func planAgentDisabledReason(
        modelID: String,
        providerID: String?,
        providers: [MimoProviderResponse],
        customProviders: [CustomProvider] = []
    ) -> String? {
        canSelectPlanAgent(
            modelID: modelID,
            providerID: providerID,
            providers: providers,
            customProviders: customProviders
        ) ? nil : "This model does not support Plan mode."
    }

    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: причина недоступности или nil.
    /// - What: локализованное объяснение при отсутствии вариантов.
    /// - Dependencies: `canShowVariantMenu`, `L.t`.
    package static func variantMenuDisabledReason(
        modelID: String,
        providerID: String?,
        providers: [MimoProviderResponse],
        customProviders: [CustomProvider] = []
    ) -> String? {
        canShowVariantMenu(
            modelID: modelID,
            providerID: providerID,
            providers: providers,
            customProviders: customProviders
        ) ? nil : "Model doesn't support reasoning variants."
    }

    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: причина недоступности или nil.
    /// - What: локализованное объяснение при выключенных инструментах.
    /// - Dependencies: `canUseTools`, `L.t`.
    package static func toolsUnavailableReason(
        modelID: String,
        providerID: String?,
        providers: [MimoProviderResponse],
        customProviders: [CustomProvider] = []
    ) -> String? {
        canUseTools(
            modelID: modelID,
            providerID: providerID,
            providers: providers,
            customProviders: customProviders
        ) ? nil : "Tools unavailable for this model or provider."
    }
}
