import Foundation

import MyCoderCore
import MyCoderStorage
/// Resolves how an outgoing message should be delivered based on the currently
/// selected provider, so sending adapts to direct / ACP / serve
/// providers instead of only the MiMo Serve path (fixes the "message sends
/// nothing" bug). Pure/testable — the send code executes the resolved route.
package enum SendRoute: Equatable, Sendable {
    /// ACP-compatible provider (handled by ACPClient).
    case acp
    /// Built-in MiMo Serve transport.
    case mimoServe
    /// OpenAI-compatible HTTP endpoint for an explicitly configured direct provider.
    case openAICompatible(baseURL: String, apiKey: String?, model: String)
    /// Nothing usable selected.
    case none
}

package enum SendRouteResolver {
    /// Determine the route for the selected provider id.
    /// - Input: selected provider/model, live server state, provider catalogs and
    ///   credential lookup (default secure transport accessor; nil only for identity projection).
    ///   Existing transport callers retain the same credential behavior.
    /// - Output: SendRoute
    /// - What: Determine the route for the selected provider id.
    /// - Dependencies: `CustomProvider`, `LocalProviderConfig`, `SendRoute`, `RetiredProviderSelection.matches`
    package static func route(
        selectedProviderID: String,
        selectedModel: String,
        serverConnected: Bool,
        isACP: Bool,
        customProviders: [CustomProvider],
        localProviders: [LocalProviderConfig],
        webProviderIDs _: [String] = [],
        serverProviderIDs: [String] = [],
        credentialLookup: ((CustomProvider) -> String?)? = { $0.getSecureAPIKey() }
    ) -> SendRoute {
        // Historical selections are tombstones, never aliases for another transport.
        guard !RetiredProviderSelection.matches(selectedProviderID, custom: customProviders, local: localProviders)
        else { return .none }
        if let local = localProviders.first(where: { $0.id == selectedProviderID }) {
            guard local.isEnabled, local.kind.supportsDirectAPI else { return .none }
            return .openAICompatible(baseURL: "\(local.apiBaseURL)/v1", apiKey: nil, model: selectedModel)
        }
        // 3) ACP provider.
        if isACP { return .acp }
        // 4) Custom cloud provider (OpenAI-compatible) selected while serve is off
        //    or the provider has its own endpoint/key. The key may live in the
        //    UserDefaults while the in-memory copy carries it too (see AppState
        //    addCustomProvider/updateCustomProvider); resolve via the secure
        //    accessor so a freshly saved key routes correctly without a restart
        //    (audit ARCH-04).
        if let custom = customProviders.first(where: { $0.id == selectedProviderID && $0.isEnabled }) {
            let normalizedKey = (credentialLookup?(custom) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .openAICompatible(baseURL: custom.baseURL,
                                     apiKey: normalizedKey.isEmpty ? nil : normalizedKey,
                                     model: selectedModel)
        }
        // 5) MiMo Serve when connected (server-provided providers).
        if serverConnected, serverProviderIDs.contains(selectedProviderID) { return .mimoServe }
        return .none
    }

    /// Whether a route is ready to send without the MiMo Serve connection.
    /// - Input: `route` — SendRoute
    /// - Output: Bool
    /// - What: Whether a route is ready to send without the MiMo Serve connection.
    /// - Dependencies: `SendRoute`
    package static func requiresServer(_ route: SendRoute) -> Bool {
        if case .mimoServe = route { return true }
        return false
    }
}

/// Explicit handling for routes that must NOT fall through into the serve
/// branch (Round 8 P3 — `.none` used to silently call createSession).
package enum SendRouteGuard {
    /// Returns a user-facing error for a `.none` route (the view shows it and
    /// stops instead of falling through into the serve branch). All other
    /// routes are handled by their own branch, so they yield nil.
    /// - Input: `route` — SendRoute, `serverConnected` — Bool
    /// - Output: String?
    /// - What: Returns a user-facing error for a `.none` route (the view shows it and stops instead of falling through into the serve branch). All other routes are handled by their own branch, so they yield nil.
    /// - Dependencies: `SendRoute`, `No`, `Choose`, `Connect`
    package static func errorMessage(for route: SendRoute, serverConnected: Bool) -> String? {
        guard case .none = route else { return nil }
        if serverConnected {
            return "No provider is ready. Choose a provider or model before sending."
        }
        return "No provider is ready. Select a configured API provider before sending."
    }
}

/// Retired selections can still be decoded with their original histories.
/// Match stored types and the reserved web namespace, never model names or URLs.
package enum RetiredProviderSelection {
    /// - Input: a stored provider id and its catalogs, including disabled records.
    /// - Output: whether this selection must never resolve to a transport.
    /// - What: guards fallback paths before looking up any credential.
    /// - Dependencies: CustomProvider, LocalProviderConfig.
    package static func matches(_ id: String, custom: [CustomProvider], local: [LocalProviderConfig]) -> Bool {
        id.hasPrefix("web:")
            || local.contains { $0.id == id && !$0.kind.supportsDirectAPI }
            || custom.contains { $0.id == id && !$0.type.supportsDirectAPI }
    }
}
