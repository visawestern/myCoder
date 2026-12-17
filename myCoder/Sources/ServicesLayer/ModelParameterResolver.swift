import Foundation
import MyCoderCore
import MyCoderStorage

/// Эффективные параметры модели: явные пользовательские переопределения
/// главнее лимита, объявленного провайдером в `/models`, а лимит провайдера
/// по умолчанию — последний резерв (книга улучшений, п. 1.1).
package enum ModelParameterResolver {

    /// - Input: id модели и (для тестов) пользовательские настройки/каталог.
    /// - Output: параметры с заполненным `maxTokens`, если он не задан явно,
    ///   а провайдер объявил лимит вывода для этой модели или свой дефолт.
    /// - What: явная настройка модели главнее лимита провайдера.
    /// - Dependencies: `ModelCallParametersStore`, `CustomProviderCatalogStore`, `providerLimit`.
    package static func parameters(for modelID: String,
                                   defaults: UserDefaults = .standard,
                                   providers: [CustomProvider]? = nil) -> ModelCallParameters {
        var params = ModelCallParametersStore.parameters(for: modelID, defaults: defaults)
        guard params.maxTokens == nil,
              let limit = providerLimit(for: modelID, providers: providers ?? CustomProviderCatalogStore.load(defaults: defaults))
        else { return params }
        params.maxTokens = limit
        return params
    }

    /// - Input: id модели, список провайдеров.
    /// - Output: лимит из карты `/models` для модели, иначе дефолт провайдера.
    /// - What: чужая модель не получает дефолт чужого провайдера.
    /// - Dependencies: `CustomProvider`.
    package static func providerLimit(for modelID: String, providers: [CustomProvider]) -> Int? {
        for provider in providers {
            let ownsModel = provider.models.contains(modelID)
                || provider.customModels.contains(modelID)
                || modelID.hasSuffix("/" + provider.name)
            if let discovered = provider.discoveredMaxOutputTokens[modelID], discovered > 0 {
                return discovered
            }
            if ownsModel, provider.defaultMaxTokens > 0 {
                return provider.defaultMaxTokens
            }
        }
        return nil
    }
}
