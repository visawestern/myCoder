import Foundation

import MyCoderCore
import MyCoderStorage
/// Resolves how an outgoing message should be delivered based on the currently
/// selected provider, so sending adapts to web / local / custom / ACP / serve
/// providers instead of only the MiMo Serve path (fixes the "message sends
/// nothing" bug). Pure/testable — the send code executes the resolved route.
package enum SendRoute: Equatable {
    /// ACP-compatible provider (handled by ACPClient).
    case acp
    /// Built-in MiMo Serve transport.
    case mimoServe
    /// OpenAI-compatible HTTP endpoint (Ollama/OpenCode/custom OpenAI providers).
    case openAICompatible(baseURL: String, apiKey: String?, model: String)
    /// Local `opencode serve` session REST API (verified live: it does NOT
    /// speak OpenAI /v1 — POST /session then POST /session/:id/message).
    /// Headers carry basic auth when the serve instance requires it.
    case openCodeServe(baseURL: String, headers: [String: String], providerID: String, model: String)
    /// Web-chat provider driven through the browser (WebChatDriver).
    case web(configID: String)
    /// Nothing usable selected.
    case none
}

package enum SendRouteResolver {
    /// Determine the route for the selected provider id.
    /// - Input: `selectedProviderID` — String, `selectedModel` — String, `serverConnected` — Bool, `isACP` — Bool, `customProviders` — [CustomProvider], `localProviders` — [LocalProviderConfig], `webProviderIDs` — [String]
    /// - Output: SendRoute
    /// - What: Determine the route for the selected provider id.
    /// - Dependencies: `CustomProvider`, `LocalProviderConfig`, `SendRoute`, `WebProviderConnectivity.configID`
    package static func route(
        selectedProviderID: String,
        selectedModel: String,
        serverConnected: Bool,
        isACP: Bool,
        customProviders: [CustomProvider],
        localProviders: [LocalProviderConfig],
        webProviderIDs: [String]
    ) -> SendRoute {
        // 1) Web provider (option id "web:<id>").
        if let webID = WebProviderConnectivity.configID(fromOptionID: selectedProviderID),
           webProviderIDs.contains(webID) {
            return .web(configID: webID)
        }
        // 2) Local provider (Ollama/STRATA) → OpenAI-compatible HTTP, except
        //    OpenCode which keeps its session REST route.
        if let local = localProviders.first(where: { $0.id == selectedProviderID && $0.isEnabled }) {
            switch local.kind {
            case .ollama, .strata:
                return .openAICompatible(baseURL: "\(local.apiBaseURL)/v1", apiKey: nil, model: selectedModel)
            case .openCode:
                return .openCodeServe(baseURL: local.apiBaseURL, headers: local.authHeaders(),
                                      providerID: local.openCodeProviderID, model: selectedModel)
            }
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
            let normalizedKey = (custom.getSecureAPIKey() ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .openAICompatible(baseURL: custom.baseURL,
                                     apiKey: normalizedKey.isEmpty ? nil : normalizedKey,
                                     model: selectedModel)
        }
        // 5) MiMo Serve when connected (server-provided providers).
        if serverConnected { return .mimoServe }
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
        return "No provider is ready. Connect a local agent, add a custom provider, configure a local model, or connect a web provider."
    }

    /// Message shown when a web route's stored config no longer exists
    /// (deleted after selection) — Round 8 R2: the old flow fell through into
    /// the serve branch and produced a confusing error.
    /// - Input: `configID` — String
    /// - Output: String?
    /// - What: Message shown when a web route's stored config no longer exists (deleted after selection) — Round 8 R2: the old flow fell through into the serve branch and produced a confusing error.
    /// - Dependencies: `The`, `Reconnect`, `Settings`
    package static func webConfigMissingMessage(configID: String) -> String? {
        "The web provider \"\(configID)\" is no longer configured. Reconnect it in Settings before sending."
    }
}
