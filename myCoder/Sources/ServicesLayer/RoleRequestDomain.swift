import Foundation
import MyCoderCore

/// Exactly the owning app's provider/preferences domain, not a process-global
/// lookup. The mutable Foundation reference stays on its owning main actor.
/// Cross-actor callers receive only a per-request quota/key-health value;
/// immutable credential and diagnostic callbacks remain independently Sendable.
@MainActor
package final class RoleRequestDomain {
    private let boundDefaults: UserDefaults
    nonisolated let credentialLookup: @Sendable (CustomProvider) -> String?
    nonisolated let diagnostics: StreamDiagnostics.Sink

    package init(defaults: UserDefaults, credentialLookup: @escaping @Sendable (CustomProvider) -> String?,
                 diagnostics: StreamDiagnostics.Sink = .live) {
        self.boundDefaults = defaults
        self.credentialLookup = credentialLookup
        self.diagnostics = diagnostics
    }

    /// - Input: physical request identity and optional captured catalog.
    /// - Output: the existing quota policy resolved against this owner's live defaults.
    /// - What: never passes the mutable preferences reference across actors.
    /// - Dependencies: QuotaPolicyResolver, CustomProviderCatalogStore.
    func resolveQuota(baseURL: String, model: String, providerID: String?, callerKey: String?,
                      providers: [CustomProvider]?) -> QuotaPolicyResolver.Resolution {
        QuotaPolicyResolver.resolve(baseURL: baseURL, model: model, providerID: providerID, callerKey: callerKey,
            providers: providers ?? CustomProviderCatalogStore.load(defaults: boundDefaults), defaults: boundDefaults)
    }

    /// - Input: resolved provider and key candidates.
    /// - Output: the existing cooldown order from this owner's live defaults.
    /// - What: returns only the current request's usable key values.
    /// - Dependencies: ProviderKeyHealthStore.eligible.
    func eligibleQuotaKeys(providerID: String, primary: String?, pool: [String])
        -> (primary: String?, pool: [String], deferred: Int) {
        ProviderKeyHealthStore.eligible(providerID: providerID, primary: primary, pool: pool, defaults: boundDefaults)
    }
}
