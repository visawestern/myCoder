import MyCoderCore
import MyCoderStorage
/// Canonical selection contract for browser-backed providers.
/// The composer and the WebChatDriver must consume the same persisted model and effort.
package enum WebProviderSelectionLogic {
    /// - Input: конфиг и доступные модели.
    /// - Output: выбранная модель; пустая строка, если моделей нет.
    /// - What: возвращает сохранённую модель, если она доступна, иначе другую доступную.
    /// - Dependencies: `WebProviderConfig`.
    package static func selectedModel(for config: WebProviderConfig, availableModels: [String]? = nil) -> String {
        let models = availableModels ?? config.allModels
        guard !models.isEmpty else { return "" }
        if models.contains(config.selectedModel) {
            return config.selectedModel
        }
        return models.first ?? ""
    }

    /// Resolve the model that the composer and browser driver may safely use.
    /// A persisted model can disappear after live discovery; never propagate
    /// that stale identifier when a real discovered replacement exists.
    /// - Input: `config` — WebProviderConfig, `availableModels` — [String]?
    /// - Output: String
    /// - What: Resolve the model that the composer and browser driver may safely use. A persisted model can disappear after live discovery; never propagate that stale identifier when a real discovered replacement exists.
    /// - Dependencies: `WebProviderConfig`
    package static func effectiveSelectedModel(for config: WebProviderConfig,
                                       availableModels: [String]? = nil) -> String {
        selectedModel(for: config, availableModels: availableModels)
    }

    /// - Input: конфиг, глобально выбранная модель, доступные модели.
    /// - Output: модель после переключения провайдера.
    /// - What: выбирает модель для нового провайдера с учётом глобального выбора и доступного списка.
    /// - Dependencies: `WebProviderConfig`.
    package static func modelForProviderSwitch(
        config: WebProviderConfig,
        globalSelectedModel: String,
        availableModels: [String]? = nil
    ) -> String {
        let models = availableModels ?? config.allModels
        if models.contains(config.selectedModel) {
            return config.selectedModel
        }
        if models.contains(globalSelectedModel) {
            return globalSelectedModel
        }
        return models.first ?? ""
    }

    /// - Input: id модели, конфиг, доступные модели.
    /// - Output: конфиг с выбранной моделью.
    /// - What: игнорирует пустой id и применяет модель, если она доступна.
    /// - Dependencies: `WebProviderConfig`.
    package static func selectingModel(_ modelID: String,
                               in config: WebProviderConfig,
                               availableModels: [String]? = nil) -> WebProviderConfig {
        guard !modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return config }
        let models = availableModels ?? config.allModels
        guard models.contains(modelID) else { return config }
        var updated = config
        updated.selectedModel = modelID
        return updated
    }

    /// - Input: конфиг и опциональный id модели.
    /// - Output: доступные уровни усилий (пусто, если у модели их нет).
    /// - What: берёт capabilities выбранной live-модели.
    /// - Dependencies: `WebProviderConfig`, `WebEffort`.
    package static func availableEfforts(for config: WebProviderConfig,
                                 modelID: String? = nil) -> [WebEffort] {
        // A profiled live model owns its own capability list. Empty means the
        // selected model has no effort/thinking control and the composer must
        // hide the custom effort selector rather than exposing a global one.
        let resolvedModelID = modelID ?? config.selectedModel
        if let model = config.discoveredModels.first(where: { $0.name == resolvedModelID }) {
            return model.availableEfforts
        }
        // A concrete but undetected/manual/stale model has no verified
        // capability profile. Do not leak aggregate levels discovered for
        // another model into this model's composer.
        if !resolvedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return []
        }
        if !config.discoveredEffortLevels.isEmpty {
            return config.discoveredEffortLevels
        }
        // The exact effort control is vendor-page state, not a universal
        // capability. Do not expose synthetic levels before live discovery.
        return []
    }

    /// - Input: effort и конфиг.
    /// - Output: конфиг с новым effort, если он доступен, иначе исходный.
    /// - What: валидирует effort и обновляет конфиг.
    /// - Dependencies: `availableEfforts`, `WebProviderConfig`.
    package static func selectingEffort(_ effort: WebEffort,
                                in config: WebProviderConfig) -> WebProviderConfig {
        guard availableEfforts(for: config).contains(effort) else { return config }
        var updated = config
        updated.effort = effort
        return updated
    }
}
