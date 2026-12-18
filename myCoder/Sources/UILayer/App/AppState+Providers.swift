import Foundation
import SwiftUI
import AppKit

/// Каталог провайдеров и правила включения.
extension AppState {
    package var providerOptions: [ProviderOption] {
        buildProviderOptions(includeDisabled: false)
    }

    /// Provider list for Settings: disabled custom/local providers stay
    /// visible so they can be re-enabled. The send picker keeps using
    /// `providerOptions`, which only exposes enabled providers.
    package var manageableProviderOptions: [ProviderOption] {
        buildProviderOptions(includeDisabled: true)
    }

    /// - Input: `includeDisabled` — включать ли отключённых.
    /// - Output: дедуплицированные опции провайдеров.
    /// - What: оборачивает `rawProviderOptions` дедупликацией.
    /// - Dependencies: `ProviderDuplicationLogic.deduplicatedOptions`, `rawProviderOptions`.
    private func buildProviderOptions(includeDisabled: Bool) -> [ProviderOption] {
        ProviderDuplicationLogic.deduplicatedOptions(
            rawProviderOptions(includeDisabled: includeDisabled)
        )
    }

    /// - Input: `includeDisabled`.
    /// - Output: сырые опции серверных, кастомных и прочих провайдеров.
    /// - What: собирает опции из источников и обогащает их статусами.
    /// - Dependencies: `ProviderSettingsLogic.allProviderOptions`, `serverProviders`, `customProviders`.
    package func rawProviderOptions(includeDisabled: Bool) -> [ProviderOption] {
        var options = ProviderSettingsLogic.allProviderOptions(
            serverProviders: serverProviders,
            customProviders: customProviders,
            includeDisabled: includeDisabled
        ).map { option in
            guard let custom = customProviders.first(where: { $0.id == option.id }),
                  custom.type == .openCodeZen else {
                return option
            }
            return ProviderOption(
                id: option.id,
                name: option.name,
                isCustom: true,
                isConnected: custom.isEnabled && !custom.models.isEmpty
            )
        }
        // Server catalog rows have no native enable flag — the switch state
        // lives in ProviderEnablementStore (user directive: one switch
        // everywhere, no status dots).
        if !includeDisabled {
            options = options.filter { option in
                option.isCustom || !ProviderEnablementStore.isDisabled(option.id, defaults: defaults)
            }
        }
        // Local providers (Ollama/OpenCode/MiMo CLI) — plan Раздел 1.
        options += LocalProviderLogic.providerOptions(
            from: LocalProviderLogic.load(),
            includeDisabled: includeDisabled
        )
        // Connected web providers (only after a confirmed browser login) — plan Раздел 13 п.4.
        // The configs come from the state's OWN defaults domain (the same domain
        // `effectiveSelectedModel`/`updateWebProvider` use) — the standard
        // domain is process-wide and leaked foreign providers into this state.
        options += WebProviderConnectivity.providerOptions(
            WebProviderStore.load(defaults: defaults)
        ).filter { includeDisabled || !ProviderEnablementStore.isDisabled($0.id, defaults: defaults) }
        return options
    }

    /// Whether a provider row is switched on. Custom and local providers keep
    /// their own flag; server catalog and web rows use the shared store.
    /// - Input: `providerID` — String
    /// - Output: Bool
    /// - What: Whether a provider row is switched on. Custom and local providers keep their own flag; server catalog and web rows use the shared store.
    /// - Dependencies: `LocalProviderLogic.load`, `ProviderEnablementStore.isDisabled`
    package func isProviderEnabled(_ providerID: String) -> Bool {
        if let custom = customProviders.first(where: { $0.id == providerID }) {
            return custom.isEnabled
        }
        if let local = LocalProviderLogic.load(defaults: defaults).first(where: { $0.id == providerID }) {
            return local.isEnabled
        }
        return !ProviderEnablementStore.isDisabled(providerID, defaults: defaults)
    }

    /// Switch a provider row on/off. The selected provider is dropped when it
    /// is switched off so the composer never keeps a dead provider.
    /// - Input: `providerID` — String, `isEnabled` — Bool
    /// - Output: нет
    /// - What: Switch a provider row on/off. The selected provider is dropped when it is switched off so the composer never keeps a dead provider.
    /// - Dependencies: `LocalProviderLogic.load`, `LocalProviderLogic.setEnabled`, `ProviderEnablementStore.setDisabled`
    package func setProviderEnabled(_ providerID: String, isEnabled: Bool) {
        if customProviders.contains(where: { $0.id == providerID }) {
            setCustomProviderEnabled(providerID, isEnabled: isEnabled)
            return
        }
        if LocalProviderLogic.load(defaults: defaults).contains(where: { $0.id == providerID }) {
            LocalProviderLogic.setEnabled(id: providerID, isEnabled: isEnabled, defaults: defaults)
        } else {
            ProviderEnablementStore.setDisabled(
                !isEnabled,
                providerID: providerID,
                defaults: defaults
            )
        }
        if !isEnabled, selectedProviderID == providerID {
            selectProvider("")
        }
        validateAndReconcileSelections()
    }

    /// Whether a model is switched on. Always derived from the persisted
    /// disable list — a view never keeps its own copy, which is what made the
    /// old row refresh only after the selection moved to another model.
    /// - Input: `providerID` — String, `modelID` — String
    /// - Output: Bool
    /// - What: Whether a model is switched on. Always derived from the persisted disable list — a view never keeps its own copy, which is what made the old row refresh only after the selection moved to another model.
    /// - Dependencies: `DisabledModelStore.isDisabled`
    package func isModelEnabled(providerID: String, modelID: String) -> Bool {
        !DisabledModelStore.isDisabled(
            providerID: providerID,
            modelID: modelID,
            defaults: defaults
        )
    }

    /// The only path that flips a model switch. Persists the flag, publishes
    /// the catalog revision so the row, the composer and the model menu change
    /// in the same pass, and keeps the selection valid when the model that was
    /// selected is the one being switched off.
    /// - Input: `providerID` — String, `modelID` — String, `isEnabled` — Bool
    /// - Output: нет
    /// - What: The only path that flips a model switch. Persists the flag, publishes the catalog revision so the row, the composer and the model menu change in the same pass, and keeps the selection valid when the model that was selected is the one being switched off.
    /// - Dependencies: `DisabledModelStore.setDisabled`
    package func setModelEnabled(providerID: String, modelID: String, isEnabled: Bool) {
        guard isModelEnabled(providerID: providerID, modelID: modelID) != isEnabled else { return }
        DisabledModelStore.setDisabled(
            !isEnabled,
            providerID: providerID,
            modelID: modelID,
            defaults: defaults
        )
        // A model leaving the catalog is a catalog change: the same revision
        // the provider list already uses, so no view needs its own counter.
        providerCatalogRevision &+= 1
        guard !isEnabled else { return }
        reconcileSelectionAfterModelDisabled(providerID: providerID, modelID: modelID)
    }

    /// - Input: id провайдера и отключённой модели.
    /// - Output: нет.
    /// - What: если выбрана именно она, выбирает первую доступную без сохранения предпочтения.
    /// - Dependencies: `modelsForSelectedProvider`, `selectModel`.
    private func reconcileSelectionAfterModelDisabled(providerID: String, modelID: String) {
        guard selectedProviderID == providerID, selectedModel == modelID else { return }
        if let replacement = modelsForSelectedProvider.first {
            // Keep the stored preference: when the model is switched back on it
            // may be restored explicitly, but nothing dead stays selected now.
            selectModel(replacement, persistPreference: false)
        } else {
            selectedModel = ""
            defaults.set("", forKey: "com.mycoder.selectedModel")
        }
    }

    /// Ids of enabled local providers (for send-routing / readiness checks).
    package var localProviderIDs: [String] {
        LocalProviderLogic.load().filter { $0.isEnabled }.map { $0.id }
    }

    /// Ids of configured web providers (for send-routing / readiness checks).
    package var webProviderIDs: [String] {
        WebProviderStore.load(defaults: defaults).map { $0.id }
    }
}
