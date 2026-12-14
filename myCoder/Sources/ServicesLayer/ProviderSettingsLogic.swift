import Foundation
import MyCoderCore
import MyCoderStorage

// ProviderOption moved to ProviderOption.swift (Foundation-only, shared with
// LocalProviderConfig without pulling the whole serve-models chain).

package enum ProviderSettingsLogic {
    package static func providerID(for modelID: String, in providers: [MimoProviderResponse]) -> String? {
        for provider in providers {
            if provider.models[modelID] != nil {
                return provider.id
            }
        }
        return nil
    }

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

    package static func models(
        for providerID: String,
        in providers: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> [String] {
        if let custom = customProviders.first(where: { $0.id == providerID && $0.isEnabled }) {
            return custom.models.sorted()
        }
        if let provider = providers.first(where: { $0.id == providerID }) {
            return provider.models.keys.sorted()
        }
        return []
    }

    package static func defaultModel(
        for providerID: String,
        in providers: [MimoProviderResponse],
        customProviders: [CustomProvider]
    ) -> String? {
        let models = models(for: providerID, in: providers, customProviders: customProviders)
        return models.first
    }

    package static func allProviderOptions(
        serverProviders: [MimoProviderResponse],
        customProviders: [CustomProvider],
        includeDisabled: Bool = false
    ) -> [ProviderOption] {
        var options = serverProviders.map {
            ProviderOption(id: $0.id, name: $0.name, isCustom: false, isConnected: true)
        }
        for custom in customProviders where includeDisabled || custom.isEnabled {
            options.append(ProviderOption(
                id: custom.id,
                name: custom.name,
                isCustom: true,
                isConnected: custom.isEnabled
            ))
        }
        return options
    }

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
        return customProviders.first(where: { $0.isEnabled && $0.models.contains(modelID) })?.id
    }

    package static func isCustomProvider(
        _ providerID: String,
        customProviders: [CustomProvider]
    ) -> Bool {
        customProviders.contains { $0.id == providerID }
    }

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
        if let meta = ModelMetadataCatalog.shared.lookup(modelID: modelID),
           let variants = meta.variants, !variants.isEmpty {
            return variants.keys.sorted()
        }
        return []
    }

    package static func defaultVariant(
        for modelID: String,
        in providers: [MimoProviderResponse],
        providerID: String? = nil
    ) -> String? {
        let variants = availableVariants(for: modelID, in: providers, providerID: providerID)
        if variants.contains("high") { return "high" }
        return variants.last
    }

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
        for custom in customProviders where custom.isEnabled {
            for modelID in custom.models.sorted() {
                if isDisabled?(custom.id, modelID) == true { continue }
                guard seen.insert(modelID).inserted else { continue }
                merged.append(modelID)
            }
        }
        return merged
    }

    package static func variantLabel(_ variant: String) -> String {
        variant.capitalized
    }
}
