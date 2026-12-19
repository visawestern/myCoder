import Foundation

import MyCoderCore
import MyCoderStorage
// ProviderOption moved to ProviderOption.swift (Foundation-only, shared with
// LocalProviderConfig without pulling the whole serve-models chain).

package enum ProviderSettingsLogic {
    /// - Input: id модели и провайдеры.
    /// - Output: id провайдера, у которого есть эта модель, или nil.
    /// - What: линейный поиск по моделям провайдеров.
    /// - Dependencies: `MimoProviderResponse`.
    package static func providerID(for modelID: String, in providers: [MimoProviderResponse]) -> String? {
        for provider in providers {
            if provider.models[modelID] != nil {
                return provider.id
            }
        }
        return nil
    }

    /// - Input: id модели, провайдеры, опциональный id провайдера.
    /// - Output: модель или nil.
    /// - What: при заданном провайдере ищет только в нём, иначе в первом подходящем.
    /// - Dependencies: `MimoProviderResponse`, `MimoProviderModel`.
    package static func model(
        for modelID: String,
        in providers: [MimoProviderResponse],
        providerID: String? = nil
    ) -> MimoProviderModel? {
        if let providerID,
           let provider = providers.first(where: { $0.id == providerID }) {
            return provider.models[modelID]
        }
        for provider in providers {
            if let model = provider.models[modelID] {
                return model
            }
        }
        return nil
    }

    /// - Input: id провайдера, серверные и кастомные провайдеры.
    /// - Output: отсортированные id моделей.
    /// - What: приоритет у включённого кастомного провайдера, затем серверного.
    /// - Dependencies: `CustomProvider`, `MimoProviderResponse`.
    package static func models(
        for providerID: String,
        in providers: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> [String] {
        if let custom = customProviders.first(where: { $0.id == providerID && $0.isEnabled }) {
            guard custom.type.supportsDirectAPI else { return [] }
            return custom.models.sorted()
        }
        if let provider = providers.first(where: { $0.id == providerID }) {
            return provider.models.keys.sorted()
        }
        return []
    }

    /// - Input: id провайдера и списки провайдеров.
    /// - Output: первая модель провайдера или nil.
    /// - What: берёт `models(...).first`.
    /// - Dependencies: `models(for:in:customProviders:)`.
    package static func defaultModel(
        for providerID: String,
        in providers: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> String? {
        let models = models(for: providerID, in: providers, customProviders: customProviders)
        return models.first
    }

    /// - Input: серверные и кастомные провайдеры, флаг отключённых.
    /// - Output: опции провайдеров: серверные подключены, кастомные по флагу.
    /// - What: собирает опции из двух источников.
    /// - Dependencies: `ProviderOption`.
    package static func allProviderOptions(
        serverProviders: [MimoProviderResponse],
        customProviders: [CustomProvider],
        includeDisabled: Bool = false
    ) -> [ProviderOption] {
        let archivedIDs = Set(customProviders.filter { !$0.type.supportsDirectAPI }.map(\.id))
        var options = serverProviders.filter { !archivedIDs.contains($0.id) }.map {
            ProviderOption(id: $0.id, name: $0.name, isCustom: false, isConnected: true)
        }
        for custom in customProviders where custom.type.supportsDirectAPI && (includeDisabled || custom.isEnabled) {
            options.append(ProviderOption(
                id: custom.id,
                name: custom.name,
                isCustom: true,
                isConnected: custom.isEnabled
            ))
        }
        return options
    }

    /// - Input: модель, выбранный провайдер, серверные и кастомные провайдеры.
    /// - Output: id провайдера для модели или nil.
    /// - What: сначала выбранный провайдер, если модель его, затем серверный, затем кастомный.
    /// - Dependencies: `models`, `providerID`.
    package static func resolveProviderID(
        for modelID: String,
        selectedProviderID: String,
        in providers: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> String? {
        guard !modelID.isEmpty else { return nil }
        if !selectedProviderID.isEmpty {
            let scoped = models(for: selectedProviderID, in: providers, customProviders: customProviders)
            if scoped.contains(modelID) {
                return selectedProviderID
            }
        }
        if let serverID = providerID(for: modelID, in: providers) {
            return serverID
        }
        return customProviders.first(where: { $0.type.supportsDirectAPI && $0.isEnabled && $0.models.contains(modelID) })?.id
    }

    /// - Input: id и кастомные провайдеры.
    /// - Output: true, если id кастомный.
    /// - What: поиск по id.
    /// - Dependencies: `CustomProvider`.
    package static func isCustomProvider(
        _ providerID: String,
        customProviders: [CustomProvider]
    ) -> Bool {
        customProviders.contains { $0.id == providerID }
    }

    /// - Input: модель, провайдеры, id провайдера, кастомные.
    /// - Output: true, если модель умеет reasoning.
    /// - What: кастомный провайдер → false, иначе capabilities?.reasoning.
    /// - Dependencies: `isCustomProvider`, `model`.
    package static func supportsReasoning(
        for modelID: String,
        in providers: [MimoProviderResponse],
        providerID: String? = nil,
        customProviders: [CustomProvider] = []
    ) -> Bool {
        if let providerID, isCustomProvider(providerID, customProviders: customProviders) {
            return false
        }
        return model(for: modelID, in: providers, providerID: providerID)?.capabilities?.reasoning == true
    }

    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: true, если модель поддерживает tool-call.
    /// - What: кастомный → его флаг, нет capabilities → true, иначе toolcall != false.
    /// - Dependencies: `model`, `CustomProvider`.
    package static func supportsToolcall(
        for modelID: String,
        providerID: String?,
        in providers: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> Bool {
        if let providerID, let custom = customProviders.first(where: { $0.id == providerID }) {
            return custom.supportsTools
        }
        guard let capabilities = model(for: modelID, in: providers, providerID: providerID)?.capabilities else {
            return true
        }
        return capabilities.toolcall != false
    }

    /// - Input: модель, провайдер, провайдеры, кастомные.
    /// - Output: true, если модель годится для plan-агента.
    /// - What: кастомный → true; plan из capabilities; иначе reasoning или toolcall.
    /// - Dependencies: `isCustomProvider`, `model`.
    package static func supportsPlanAgent(
        for modelID: String,
        providerID: String?,
        in providers: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> Bool {
        if let providerID, isCustomProvider(providerID, customProviders: customProviders) {
            return true
        }
        guard let capabilities = model(for: modelID, in: providers, providerID: providerID)?.capabilities else {
            return true
        }
        if capabilities.plan == true { return true }
        if capabilities.plan == false { return false }
        return capabilities.reasoning == true || capabilities.toolcall != false
    }

    /// - Input: модель, провайдеры, провайдер, кастомные.
    /// - Output: отсортированные варианты усилий.
    /// - What: берёт варианты модели при reasoning, иначе из каталога метаданных.
    /// - Dependencies: `supportsReasoning`, `model`, `ModelMetadataCatalog`.
    package static func availableVariants(
        for modelID: String,
        in providers: [MimoProviderResponse],
        providerID: String? = nil,
        customProviders: [CustomProvider] = []
    ) -> [String] {
        if supportsReasoning(
            for: modelID,
            in: providers,
            providerID: providerID,
            customProviders: customProviders
        ),
           let variants = model(for: modelID, in: providers, providerID: providerID)?.variants,
           !variants.isEmpty {
            return variants.keys.sorted()
        }
        // Many providers do not report reasoning variants themselves, but the
        // bundled metadata catalog knows them (e.g. mercury-3 → low/medium/
        // high). Without this fallback the effort selector in the composer
        // never appears for such models (user directive 2026-10-30).
        if let meta = ModelMetadataCatalog.bundled.lookup(modelID: modelID),
           let variants = meta.variants, !variants.isEmpty {
            return variants.keys.sorted()
        }
        return []
    }

    /// - Input: модель, провайдеры, провайдер.
    /// - Output: «high», если доступен, иначе последний вариант.
    /// - What: выбирает дефолт из доступных.
    /// - Dependencies: `availableVariants`.
    package static func defaultVariant(
        for modelID: String,
        in providers: [MimoProviderResponse],
        providerID: String? = nil
    ) -> String? {
        let variants = availableVariants(for: modelID, in: providers, providerID: providerID)
        if variants.contains("high") { return "high" }
        return variants.last
    }

    /// - Input: вариант, модель, провайдеры, провайдер, кастомные.
    /// - Output: валидный вариант или nil, если вариантов нет.
    /// - What: оставляет запрошенный, если доступен, иначе дефолт.
    /// - Dependencies: `availableVariants`, `defaultVariant`.
    package static func normalizedVariant(
        _ variant: String?,
        for modelID: String,
        in providers: [MimoProviderResponse],
        providerID: String? = nil,
        customProviders: [CustomProvider] = []
    ) -> String? {
        let available = availableVariants(
            for: modelID,
            in: providers,
            providerID: providerID,
            customProviders: customProviders
        )
        guard !available.isEmpty else { return nil }
        if let variant, available.contains(variant) {
            return variant
        }
        return defaultVariant(for: modelID, in: providers, providerID: providerID)
    }

    /// - Input: серверные/кастомные провайдеры и фильтр отключённых.
    /// - Output: уникальные id моделей в стабильном порядке.
    /// - What: идёт по серверным, затем включённым кастомным, пропуская disabled.
    /// - Dependencies: `CustomProvider`, `MimoProviderResponse`.
    package static func mergeModelIDs(
        serverProviders: [MimoProviderResponse],
        customProviders: [CustomProvider],
        isDisabled: ((String, String) -> Bool)? = nil
    ) -> [String] {
        var seen = Set<String>()
        var merged: [String] = []
        for provider in serverProviders {
            for modelID in provider.models.keys.sorted() {
                if isDisabled?(provider.id, modelID) == true { continue }
                guard seen.insert(modelID).inserted else { continue }
                merged.append(modelID)
            }
        }
        for custom in customProviders where custom.type.supportsDirectAPI && custom.isEnabled {
            for modelID in custom.models.sorted() {
                if isDisabled?(custom.id, modelID) == true { continue }
                guard seen.insert(modelID).inserted else { continue }
                merged.append(modelID)
            }
        }
        return merged
    }

    /// - Input: `variant`.
    /// - Output: вариант с заглавной буквы.
    /// - What: человекочитаемая подпись.
    /// - Dependencies: нет.
    package static func variantLabel(_ variant: String) -> String {
        variant.capitalized
    }
}
