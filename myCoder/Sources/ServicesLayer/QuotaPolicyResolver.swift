import Foundation

import MyCoderCore
import MyCoderStorage

/// Resolves the effective quota limits for one outgoing request from the
/// configured providers and per-model parameters.
///
/// Input: base URL the request goes to, model id, the custom provider catalog
/// and the per-model parameter store.
/// Output: `QuotaGate.Limits` (all zero → unlimited) plus the provider's API
/// key pool and primary key.
/// Dependencies: `CustomProvider`, `ModelCallParametersStore`,
/// `ProviderAPIKeyPoolStore`.
package enum QuotaPolicyResolver {
    package struct Resolution: Sendable {
        package let limits: QuotaGate.Limits
        package let primaryKey: String?
        package let pool: [String]
        package let providerID: String?
        package let unavailable: Bool

        package init(limits: QuotaGate.Limits, primaryKey: String? = nil, pool: [String],
                     providerID: String? = nil, unavailable: Bool = false) {
            self.limits = limits
            self.primaryKey = primaryKey
            self.pool = pool
            self.providerID = providerID
            self.unavailable = unavailable
        }

    }

    /// - Input: endpoint, explicit identity/key if supplied, model and saved provider catalog.
    /// - Output: one matching provider's quota/key policy, or an unbound request policy.
    /// - What: keys and pools are only inherited from a unique, enabled direct API account.
    /// - Dependencies: CustomProvider, ProviderAPIKeyPoolStore, RetiredProviderSelection.
    package static func resolve(baseURL: String,
                        model: String,
                        providerID: String? = nil,
                        callerKey: String? = nil,
                        providers: [CustomProvider],
                        modelParams: [String: ModelCallParameters]? = nil,
                        defaults: UserDefaults = .standard) -> Resolution {
        var limits = QuotaGate.Limits()
        let unbound = Resolution(limits: limits, primaryKey: callerKey, pool: [])
        let identity = providerID.flatMap { $0.isEmpty ? nil : $0 }
        if let identity {
            if RetiredProviderSelection.matches(identity, custom: providers, local: LocalProviderLogic.load(defaults: defaults))
                || providers.contains(where: { $0.id == identity && !$0.isEnabled }) {
                return Resolution(limits: limits, pool: [], unavailable: true)
            }
        }

        let archivedIDs = Set(providers.filter { !$0.type.supportsDirectAPI }.map(\.id))
        let requestedBase = normalized(baseURL)
        let matches = providers.filter { provider in
            provider.isEnabled && provider.type.supportsDirectAPI
                && !(provider.type == .acp && provider.acpEnabled)
                && !archivedIDs.contains(provider.id)
                && (identity == nil || provider.id == identity)
                && !requestedBase.isEmpty && normalized(provider.baseURL) == requestedBase
        }
        guard matches.count == 1, let provider = matches.first,
              providers.filter({ $0.id == provider.id }).count == 1 else { return unbound }

        // Read only the matched account's key, using the same UserDefaults domain
        // as its catalog/pool. Old rows may still hold a plain legacy key.
        let stored = defaults.string(forKey: "api_key_\(provider.id)") ?? provider.apiKey
        let savedKey = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        // An explicit override (including "") stays bound to the caller, never
        // to the catalog's saved key, quota identity or rotation pool.
        if let callerKey, callerKey != savedKey || callerKey.isEmpty { return unbound }

        limits.provider = QuotaGateLogic.Policy(
            requestLimit: max(0, provider.requestLimitPerMinute),
            tokenQuota: max(0, provider.tokenQuotaPerMinute)
        )
        limits.perKey = QuotaGateLogic.Policy(requestLimit: max(0, provider.apiKeyLimitPerMinute), tokenQuota: 0)
        if let params = (modelParams ?? ModelCallParametersStore.loadAll(defaults: defaults))[model] {
            if let requestLimit = params.requestLimitPerMinute {
                limits.model.requestLimit = max(0, requestLimit)
            }
            if let tokenQuota = params.tokenQuotaPerMinute {
                limits.model.tokenQuota = max(0, tokenQuota)
            }
        }
        let primaryKey = callerKey ?? (savedKey.isEmpty ? nil : savedKey)
        SecretRedactor.register(primaryKey)
        return Resolution(limits: limits, primaryKey: primaryKey,
                          pool: ProviderAPIKeyPoolStore.load(providerID: provider.id, defaults: defaults),
                          providerID: provider.id)
    }

    /// - Input: API base URL as passed by the caller or saved in the account.
    /// - Output: whitespace- and trailing slash-trimmed URL (path case retained).
    /// - What: normalizes equivalent catalog spellings without changing origin or path.
    /// - Dependencies: Foundation CharacterSet.
    private static func normalized(_ baseURL: String) -> String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}
