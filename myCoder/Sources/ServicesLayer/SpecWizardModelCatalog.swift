import Foundation

import MyCoderCore
import MyCoderStorage
/// One selectable model in the spec wizard, together with everything the
/// picker can honestly say about it. The wizard needs the provider id because
/// a model id is not unique across providers (`gpt-4o` can exist in several
/// catalogs) and because routing must not depend on the app-wide selection.
package struct SpecModelOption: Identifiable, Equatable {
    package let providerID: String
    package let providerName: String
    package let modelID: String
    package let metadata: SpecModelMetadata

    package var id: String { providerID + "\u{1F}" + modelID }
    package var displayName: String { metadata.displayName }
}

/// Metadata shown in the hover card. Optional capability fields are
/// deliberately tri-state: `nil` means "not reported", never "no".
package struct SpecModelMetadata: Equatable {
    package enum Source: String, Equatable {
        case custom
        case local

        package var icon: String {
            switch self {
            case .custom: return "cloud"
            case .local: return "desktopcomputer"
            }
        }

        package var label: String {
            switch self {
            case .custom: return "Cloud"
            case .local: return "Local"
            }
        }
    }

    package var source: Source
    package var displayName: String
    /// Context window reported by the provider or the bundled catalog.
    package var contextWindow: Int?
    /// Concrete window used by the app (reported value or catalog default).
    package var effectiveContextWindow: Int
    package var outputLimit: Int?
    package var effectiveOutputLimit: Int
    package var reasoning: Bool?
    package var toolCall: Bool?
    package var plan: Bool?
    package var vision: Bool?
    package var imageGeneration: Bool?
    /// Cost per 1M tokens, when the catalog reports it.
    package var costInput: Double?
    package var costOutput: Double?
    package var description: String?
    package var isFree: Bool

    package var isContextReported: Bool { contextWindow != nil }
}

/// A provider node in the wizard's model tree. Only providers the wizard can
/// address directly are included: a chat session or a browser transport would
/// create visible side effects the wizard must not have.
package struct SpecModelGroup: Identifiable, Equatable {
    package let providerID: String
    package let providerName: String
    package let source: SpecModelMetadata.Source
    package let models: [SpecModelOption]

    package var id: String { providerID }
}

/// Builds the provider → model tree for the wizard's planning/coding pickers.
/// Pure logic: every value comes from configured providers, the bundled
/// metadata catalog, user overrides — nothing
/// is invented. Disabled providers and disabled models never appear.
package enum SpecWizardModelCatalog {
    /// - Input: серверные, кастомные и локальные провайдеры, `defaults`.
    /// - Output: сгруппированные модели для визарда.
    /// - What: объединяет источники моделей в группы.
    /// - Dependencies: `MimoProviderResponse`, `CustomProvider`, `LocalProviderConfig`, `SpecModelGroup`.
    package static func groups(
        serverProviders: [MimoProviderResponse],
        customProviders: [CustomProvider],
        localProviders: [LocalProviderConfig],
        defaults: UserDefaults = .standard
    ) -> [SpecModelGroup] {
        let overrides = ModelMetadataStore.loadAll(defaults: defaults)
        var groups: [SpecModelGroup] = []

        let customGroups = customProviders
            .filter { $0.type.supportsDirectAPI && $0.isEnabled && !$0.acpEnabled }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .compactMap { provider -> SpecModelGroup? in
                let models = provider.models
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                    .filter {
                        !DisabledModelStore.isDisabled(
                            providerID: provider.id,
                            modelID: $0,
                            defaults: defaults
                        )
                    }
                    .map { modelID in
                        option(
                            modelID: modelID,
                            providerID: provider.id,
                            providerName: provider.name,
                            source: .custom,
                            serverProviders: serverProviders,
                            override: overrides[ModelMetadataStore.key(
                                providerID: provider.id,
                                modelID: modelID
                            )],
                            supportsTools: provider.supportsTools
                        )
                    }
                guard !models.isEmpty else { return nil }
                return SpecModelGroup(
                    providerID: provider.id,
                    providerName: provider.name,
                    source: .custom,
                    models: models
                )
            }
        groups.append(contentsOf: customGroups)

        let localGroups = localProviders
            .filter { $0.kind.supportsDirectAPI && $0.isEnabled }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .compactMap { provider -> SpecModelGroup? in
                let models = provider.models
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                    .filter {
                        !DisabledModelStore.isDisabled(
                            providerID: provider.id,
                            modelID: $0,
                            defaults: defaults
                        )
                    }
                    .map { modelID in
                        option(
                            modelID: modelID,
                            providerID: provider.id,
                            providerName: provider.displayName,
                            source: .local,
                            serverProviders: serverProviders,
                            override: overrides[ModelMetadataStore.key(
                                providerID: provider.id,
                                modelID: modelID
                            )],
                            supportsTools: nil
                        )
                    }
                guard !models.isEmpty else { return nil }
                return SpecModelGroup(
                    providerID: provider.id,
                    providerName: provider.displayName,
                    source: .local,
                    models: models
                )
            }
        groups.append(contentsOf: localGroups)

        return groups
    }

    /// The option matching a stored draft selection, if the provider/model is
    /// still available. A non-empty provider id must match exactly; an empty
    /// one falls back to the first model with that id for older drafts.
    /// - Input: `providerID` — String, `modelID` — String, `groups` — [SpecModelGroup]
    /// - Output: SpecModelOption?
    /// - What: The option matching a stored draft selection, if the provider/model is still available. A non-empty provider id must match exactly; an empty one falls back to the first model with that id for older drafts.
    /// - Dependencies: `SpecModelGroup`, `SpecModelOption`
    package static func option(
        providerID: String,
        modelID: String,
        in groups: [SpecModelGroup]
    ) -> SpecModelOption? {
        if !providerID.isEmpty {
            return groups.first(where: { $0.providerID == providerID })?
                .models.first(where: { $0.modelID == modelID })
        }
        return groups.lazy.flatMap { $0.models }.first(where: { $0.modelID == modelID })
    }

    /// Clears a preset the wizard cannot actually route: a disabled provider,
    /// a disabled model, or a chat-only provider that is not in the tree.
    /// A draft with an empty provider id is left alone so older drafts keep
    /// their app-wide fallback. Without this, the setup step would look
    /// configured and then fail with "unsupported route" on the first turn.
    /// - Input: `providerID` — inout String, `modelID` — inout String, `groups` — [SpecModelGroup]
    /// - Output: нет
    /// - What: Clears a preset the wizard cannot actually route: a disabled provider, a disabled model, or a chat-only provider that is not in the tree. A draft with an empty provider id is left alone so older drafts keep their app-wide fallback. Without this, the setup step would look configured and then fail with "unsupported route" on the first turn.
    /// - Dependencies: `SpecModelGroup`
    package static func pruneUnroutableSelection(
        providerID: inout String,
        modelID: inout String,
        groups: [SpecModelGroup]
    ) {
        guard !providerID.isEmpty else { return }
        guard option(providerID: providerID, modelID: modelID, in: groups) == nil else {
            return
        }
        providerID = ""
        modelID = ""
    }

    // MARK: - Providers

    // MARK: - Metadata

    /// - Input: id/имя модели и провайдера, источник, серверные провайдеры.
    /// - Output: опция модели для визарда.
    /// - What: собирает метаданные опции из доступных источников.
    /// - Dependencies: `SpecModelMetadata.Source`.
    private static func option(
        modelID: String,
        providerID: String,
        providerName: String,
        source: SpecModelMetadata.Source,
        serverProviders: [MimoProviderResponse],
        override: ModelMetadataOverride?,
        supportsTools: Bool?
    ) -> SpecModelOption {
        let catalogModel = ProviderSettingsLogic.model(for: modelID, in: serverProviders)
        let resolved = ModelMetadataResolver.resolve(
            modelID: modelID,
            providerID: providerID,
            serverModel: catalogModel,
            override: override
        )
        let context = resolved?.limit?.context
        let output = resolved?.limit?.output
        let capabilities = resolved?.capabilities
        let cost = resolved?.cost

        let metadata = SpecModelMetadata(
            source: source,
            displayName: resolved?.name ?? ModelGroupingLogic.splitModelID(modelID).name,
            contextWindow: context,
            effectiveContextWindow: ContextWindowCatalog.limit(for: modelID, reported: context),
            outputLimit: output,
            effectiveOutputLimit: ContextWindowCatalog.outputLimit(for: modelID, reported: output),
            reasoning: capabilities?.reasoning,
            toolCall: capabilities?.toolcall ?? supportsTools,
            plan: capabilities?.plan,
            vision: capabilities?.vision,
            imageGeneration: capabilities?.imagegen,
            costInput: cost?.input,
            costOutput: cost?.output,
            description: nil,
            isFree: (cost?.input ?? -1) == 0 && (cost?.output ?? -1) == 0
        )
        return SpecModelOption(
            providerID: providerID,
            providerName: providerName,
            modelID: modelID,
            metadata: metadata
        )
    }
}
