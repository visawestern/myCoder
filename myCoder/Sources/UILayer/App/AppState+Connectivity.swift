import Foundation

/// Состояние связи с выбранным провайдером.
extension AppState {
    package var selectedProviderConnected: Bool {
        let providerID = selectedProviderID
        // Read the owning observable on every lookup, even on a warm cache hit.
        let matchesEnabledServer = serverProviders.contains { $0.id == providerID }
            && !ProviderEnablementStore.isDisabled(providerID, defaults: defaults)
        let serverReadiness: Bool? = matchesEnabledServer ? serverConnected : nil
        return providerStatus.connectionStatus(for: providerID, serverReadiness: serverReadiness) { remembered in
            computeSelectedProviderConnected(providerID: providerID, serverReadiness: serverReadiness,
                                             remembered: remembered)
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

    /// - Input: selected provider ID, live server readiness, and remembered probe for that ID.
    /// - Output: true if the selected provider is available.
    /// - What: combines the captured probe result with the active provider configuration.
    /// - Dependencies: `ProviderConnectionStatusLogic`, `LocalProviderLogic`.
    private func computeSelectedProviderConnected(providerID: String, serverReadiness: Bool?,
                                                  remembered: Bool?) -> Bool {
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
            serverProviderIDs: serverReadiness == nil ? [] : [providerID],
            serverConnected: serverReadiness == true,
            webConnected: nil,
            localEnabled: localEnabled,
            customReady: customReady,
            remembered: remembered
        )
    }
}
