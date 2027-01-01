import Foundation
import MyCoderCore

#if DEBUG
/// Only an explicit, retained test wire can create the memory reader domain.
package protocol LocalReaderFixtureTransport: DirectChatTransport, Sendable {}
#endif

/// Exactly the owning app's provider/preferences domain, not a process-global
/// lookup. The mutable Foundation reference stays on its owning main actor.
/// Cross-actor callers receive only a per-request quota/key-health value;
/// immutable credential and diagnostic callbacks remain independently Sendable.
@MainActor
package final class RoleRequestDomain {
    private let boundDefaults: UserDefaults?
    #if DEBUG
    private let testLocalReader: RotationTarget?
    nonisolated let testReaderWire: (any LocalReaderFixtureTransport)?
    #endif
    nonisolated let credentialLookup: @Sendable (CustomProvider) -> String?
    nonisolated let diagnostics: StreamDiagnostics.Sink

    package init(defaults: UserDefaults, credentialLookup: @escaping @Sendable (CustomProvider) -> String?,
                 diagnostics: StreamDiagnostics.Sink = .live) {
        self.boundDefaults = defaults
        #if DEBUG
        self.testLocalReader = nil
        self.testReaderWire = nil
        #endif
        self.credentialLookup = credentialLookup
        self.diagnostics = diagnostics
    }

    #if DEBUG
    /// One exact anonymous loopback reader for an injected in-memory test wire.
    /// This path never opens preferences or provides credentials.
    package init(testLocalReader: RotationTarget, wire: any LocalReaderFixtureTransport) {
        boundDefaults = nil
        self.testLocalReader = testLocalReader
        self.testReaderWire = wire
        credentialLookup = { _ in nil }
        diagnostics = .init(isEnabled: { false }, log: { _ in })
    }

    /// - Input: exact physical route and empty custom-provider fixture catalog.
    /// - Output: unbound no-key quota only for the captured inert loopback.
    /// - What: deny every changed endpoint/model/owner/credential; no fallback.
    /// - Dependencies: exact RotationTarget and the private fixture's port 1.
    private func testQuota(baseURL: String, model: String, providerID: String?, callerKey: String?,
                           providers: [CustomProvider]?) -> QuotaPolicyResolver.Resolution {
        let same = testLocalReader.map { target in
            let exactOwner = providerID.map { target.providerID.utf8.elementsEqual($0.utf8) } == true
            return TestRunDetector.isRunningTests && target.baseURL == "http://127.0.0.1:1/v1"
                && target.apiKey == nil && callerKey == nil && providers?.isEmpty == true && exactOwner
                && target.baseURL.utf8.elementsEqual(baseURL.utf8) && target.model.utf8.elementsEqual(model.utf8)
        } ?? false
        return .init(limits: .init(), pool: [], unavailable: !same)
    }
    #endif

    /// - Input: physical request identity and optional captured catalog.
    /// - Output: the existing quota policy resolved against this owner's live defaults.
    /// - What: never passes the mutable preferences reference across actors.
    /// - Dependencies: QuotaPolicyResolver, CustomProviderCatalogStore.
    func resolveQuota(baseURL: String, model: String, providerID: String?, callerKey: String?,
                      providers: [CustomProvider]?) -> QuotaPolicyResolver.Resolution {
        guard let boundDefaults else {
            #if DEBUG
            return testQuota(baseURL: baseURL, model: model, providerID: providerID, callerKey: callerKey,
                             providers: providers)
            #else
            return .init(limits: .init(), pool: [], unavailable: true)
            #endif
        }
        return QuotaPolicyResolver.resolve(baseURL: baseURL, model: model, providerID: providerID, callerKey: callerKey,
            providers: providers ?? CustomProviderCatalogStore.load(defaults: boundDefaults), defaults: boundDefaults)
    }

    /// - Input: resolved provider and key candidates.
    /// - Output: the existing cooldown order from this owner's live defaults.
    /// - What: returns only the current request's usable key values.
    /// - Dependencies: ProviderKeyHealthStore.eligible.
    func eligibleQuotaKeys(providerID: String, primary: String?, pool: [String])
        -> (primary: String?, pool: [String], deferred: Int) {
        guard let boundDefaults else { return (nil, [], 0) }
        return ProviderKeyHealthStore.eligible(providerID: providerID, primary: primary, pool: pool, defaults: boundDefaults)
    }
}
