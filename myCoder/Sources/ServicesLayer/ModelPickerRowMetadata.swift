import Foundation

import MyCoderCore
import MyCoderStorage
/// Everything a model row in the composer dropdown needs, computed once per
/// dropdown open instead of once per row per render.
package struct ModelPickerRowMetadata: Equatable {
    package var isSelected = false
    package var badges: [ModelCapabilityBadge] = []
    package var context: Int? = nil
    package var isInternal = false
    package var canBeInternal = false

    package init(isSelected: Bool = false, badges: [ModelCapabilityBadge] = [], context: Int? = nil, isInternal: Bool = false, canBeInternal: Bool = false) {
        self.isSelected = isSelected
        self.badges = badges
        self.context = context
        self.isInternal = isInternal
        self.canBeInternal = canBeInternal
    }
}

package enum ModelPickerRowMetadataBuilder {

    /// Builds row metadata for every model of the selected provider.
    ///
    /// `canBeInternalForProvider` does not depend on the model id, so it is
    /// passed in precomputed — the old per-row path re-ran
    /// `InternalModelResolver.route`, which for custom providers (e.g.
    /// OpenRouter) hit the UserDefaults once per model. Thousands of UserDefaults
    /// lookups on the main thread froze the dropdown for large catalogs
    /// (user report 2026-11-12).
    /// - Input: `modelIDs` — [String], `providerID` — String, `selectedModel` — String, `effectiveModel` — String, `serverProviders` — [MimoProviderResponse], `isInternal` — (String) -> Bool, `canBeInternalForProvider` — Bool
    /// - Output: [String: ModelPickerRowMetadata]
    /// - What: Builds row metadata for every model of the selected provider.
    /// - Dependencies: `MimoProviderResponse`, `ModelPickerRowMetadata`, `ModelSelectionPresentationLogic.isSelected`, `ModelCapabilityLogic.badges`, `ModelCapabilityLogic.contextWindow`
    package static func build(
        modelIDs: [String],
        providerID: String,
        selectedModel: String,
        effectiveModel: String,
        serverProviders: [MimoProviderResponse],
        isInternal: (String) -> Bool,
        canBeInternalForProvider: Bool
    ) -> [String: ModelPickerRowMetadata] {
        let providerParam: String? = providerID.isEmpty ? nil : providerID
        var metadata: [String: ModelPickerRowMetadata] = [:]
        metadata.reserveCapacity(modelIDs.count)
        for modelID in modelIDs {
            metadata[modelID] = ModelPickerRowMetadata(
                isSelected: ModelSelectionPresentationLogic.isSelected(
                    candidate: modelID,
                    selectedModel: selectedModel,
                    effectiveModel: effectiveModel
                ),
                badges: ModelCapabilityLogic.badges(
                    for: modelID,
                    in: serverProviders,
                    providerID: providerParam
                ),
                context: ModelCapabilityLogic.contextWindow(
                    for: modelID,
                    in: serverProviders,
                    providerID: providerParam
                ),
                isInternal: isInternal(modelID),
                canBeInternal: canBeInternalForProvider
            )
        }
        return metadata
    }

    /// Whether ANY model of the selected provider can be marked internal.
    ///
    /// This mirrors the semantics of `InternalModelResolver.route` for a
    /// representative model id, but never touches credential storage: the
    /// result depends only on provider config presence/enablement, so there is
    /// no UserDefaults/UserDefaults read on dropdown open.
    /// - Input: `providerID` — String, `modelIDs` — [String], `customProviders` — [CustomProvider], `localProviders` — [LocalProviderConfig], `serverProviders` — [MimoProviderResponse]
    /// - Output: Bool
    /// - What: Whether ANY model of the selected provider can be marked internal.
    /// - Dependencies: `CustomProvider`, `LocalProviderConfig`, `MimoProviderResponse`, `ServerProviderCatalogStore.load`
    package static func canBeInternalForProvider(
        providerID: String,
        modelIDs: [String],
        customProviders: [CustomProvider],
        localProviders: [LocalProviderConfig],
        serverProviders: [MimoProviderResponse]
    ) -> Bool {
        guard !providerID.isEmpty, !modelIDs.isEmpty else { return false }
        if customProviders.contains(where: { $0.id == providerID && $0.isEnabled }) {
            return true
        }
        if localProviders.contains(where: { $0.id == providerID && $0.isEnabled }) {
            return true
        }
        let servers = serverProviders.isEmpty ? ServerProviderCatalogStore.load() : serverProviders
        return servers.contains(where: { $0.id == providerID })
    }
}
