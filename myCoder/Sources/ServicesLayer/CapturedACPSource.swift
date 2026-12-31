import Foundation

import MyCoderCore
import MyCoderStorage

/// Immutable source of one already selected external ACP turn. A later picker
/// selection cannot grant a new endpoint, model, argument set or credential.
package struct CapturedACPSource: Sendable {
    package let providerID: String
    package let model: String
    package let agent: String
    package let variant: String?
    package let parameters: ModelCallParameters
    private let configuredBaseURL: String
    private let baseURL: URL
    private let apiKey: String

    /// - Input: resolved original route and its actual catalog, model, mode, variant and parameters.
    /// - Output: immutable ACP request source or nil, never a fallback to another route.
    /// - What: only the exact enabled ACP custom provider may supply this endpoint and its credential.
    /// - Dependencies: SendRoute, RetiredProviderSelection, CustomProvider, LocalProviderConfig.
    package static func capture(route: SendRoute, providerID: String, model: String,
        mode: AgentMode, variant: String?, parameters: ModelCallParameters,
        custom: [CustomProvider], local: [LocalProviderConfig]) -> Self? {
        guard route == .acp, !model.isEmpty,
              let provider = configuredProvider(providerID, custom: custom, local: local),
              let url = URL(string: provider.baseURL), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return Self(providerID: providerID, model: model, agent: SessionSendLogic.sendMode(for: mode),
            variant: variant, parameters: parameters, configuredBaseURL: provider.baseURL,
            baseURL: url, apiKey: provider.apiKey)
    }

    /// - Input: original provider ID and current catalogs, independent of visible selection.
    /// - Output: one exact enabled ACP provider or nil.
    /// - What: refuse ambiguous IDs, aliases, disabled or retired providers and local collisions.
    /// - Dependencies: RetiredProviderSelection.
    private static func configuredProvider(_ id: String, custom: [CustomProvider],
        local: [LocalProviderConfig]) -> CustomProvider? {
        guard !id.isEmpty, !local.contains(where: { $0.id == id }),
              !RetiredProviderSelection.matches(id, custom: custom, local: local) else { return nil }
        let matches = custom.filter { $0.id == id }
        guard matches.count == 1, let value = matches.first,
              value.id.utf8.elementsEqual(id.utf8), value.isEnabled,
              value.type == .acp, value.acpEnabled else { return nil }
        return value
    }

    /// - Input: current catalogs for the same configured owner.
    /// - Output: no value on success, or a nonretryable changed-route error.
    /// - What: a replacement/disablement or edited endpoint/key cannot reuse the captured request.
    /// - Dependencies: exact immutable source and existing route invalidation.
    package func validate(custom: [CustomProvider], local: [LocalProviderConfig]) throws {
        guard let provider = Self.configuredProvider(providerID, custom: custom, local: local),
              provider.baseURL.utf8.elementsEqual(configuredBaseURL.utf8),
              provider.apiKey.utf8.elementsEqual(apiKey.utf8) else { throw DirectRouteInvalidated() }
    }

    /// - Input: original model messages, owner authorization, retry affordances and optional injected test session.
    /// - Output: the bound external reply, including the existing output-limit semantics.
    /// - What: call the captured client only; the owner is checked at every physical attempt and receipt.
    /// - Dependencies: ACPClient, ExternalAgentReply, DirectRequestDispatch.
    package func reply(messages: [ACPRequestMessage], retryNow: RetryNowSignal?,
        authorizeDispatch: @escaping DirectRequestDispatch.Authorization,
        session: URLSession? = nil, onRetry: @escaping (RetryNotice) async -> Void) async throws -> ExternalAgentReply {
        let client = ACPClient(baseURL: baseURL, apiKey: apiKey, session: session)
        return try await ExternalAgentReply.acp(client: client, messages: messages, model: model, agent: agent,
            variant: variant, parameters: parameters, providerID: providerID, retryNow: retryNow,
            authorizeDispatch: authorizeDispatch, onRetry: onRetry)
    }
}
