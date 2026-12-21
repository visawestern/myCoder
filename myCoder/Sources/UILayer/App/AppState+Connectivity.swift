import Foundation

/// Состояние связи с выбранным провайдером.
extension AppState {
    package var selectedProviderConnected: Bool {
        let providerID = selectedProviderID
        return providerStatus.connectionStatus(for: providerID) { remembered in
            computeSelectedProviderConnected(providerID: providerID, remembered: remembered)
        }
    }

    /// Invalidate the connectivity cache (call after login/logout/session
    /// capture so the UI reflects the new state immediately).
    /// - Input: нет
    /// - Output: нет
    /// - What: Invalidate the connectivity cache (call after login/logout/session capture so the UI reflects the new state immediately).
    /// - Dependencies: `ProviderStatusState`.
    package func invalidateProviderConnectedCache() {
        providerStatus.invalidateConnectionCache()
    }

    /// - Input: selected provider ID and the most recent remembered result for that ID.
    /// - Output: true if the selected provider is available.
    /// - What: combines the captured probe result with the active provider configuration.
    /// - Dependencies: `ProviderConnectionStatusLogic`, `LocalProviderLogic`, `ProviderEnablementStore`.
    private func computeSelectedProviderConnected(providerID: String, remembered: Bool?) -> Bool {
        guard !isRetiredProvider(providerID) else { return false }
        let localEnabled = LocalProviderLogic.load(defaults: defaults).contains {
            $0.id == providerID && $0.isEnabled
        }
        let customReady = customProviders.contains {
            $0.id == providerID
                && $0.isEnabled
                && (!$0.requiresAPIKey || !$0.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        return ProviderConnectionStatusLogic.isConnected(
            selectedID: providerID,
            serverProviderIDs: serverProviders
                .filter { !ProviderEnablementStore.isDisabled($0.id, defaults: defaults) }
                .map(\.id),
            serverConnected: serverConnected,
            webConnected: nil,
            localEnabled: localEnabled,
            customReady: customReady,
            remembered: remembered
        )
    }
}
