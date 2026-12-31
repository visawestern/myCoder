import Foundation
import MyCoderCore
import MyCoderStorage

/// Immutable, state-bound direct routes for one completed review. A stale
/// owner cannot resolve via another defaults domain or silently switch accounts.
@MainActor
package final class OwnedInternalReviewRoutes {
    private struct Entry: Sendable {
        let ref: InternalModelRef
        let route: SpecPlannerRoute?
        let evidence: [Data]
    }

    private nonisolated let entries: [Entry]
    private let custom: [CustomProvider]
    private let defaults: UserDefaults
    private let home: URL
    private let catalog: Data
    private let diagnostics: StreamDiagnostics.Sink

    /// - Input: ordered model refs and the retained AppState catalogs, settings and home.
    /// - Output: immutable eligible routes, including explicit unavailable entries.
    /// - What: use only this settings domain; an ambiguous or retired provider supplies no route.
    /// - Dependencies: existing InternalModelResolver, quota policy and direct serializer.
    package init?(refs: [InternalModelRef], custom: [CustomProvider], local: [LocalProviderConfig],
                  defaults: UserDefaults, home: URL) {
        guard let catalog = Self.catalogEvidence(custom: custom, local: local) else { return nil }
        self.custom = custom
        self.defaults = defaults
        self.home = home
        self.catalog = catalog
        entries = refs.map { Self.entry($0, custom: custom, local: local, defaults: defaults) }
        let enabled = StreamDiagnostics.diagnosticsEnabled(defaults: defaults)
        let url = StreamDiagnostics.diagnosticURL(channel: .sse, homeDirectory: home)
        diagnostics = .init(isEnabled: { enabled }, log: { line in
            if enabled { LogFile.append(line + "\n", to: url) }
        })
    }

    /// - Input: current state-owned settings and actual ordered refs/catalogs.
    /// - Output: false on any observed account, domain, endpoint or key/pool revision.
    /// - What: immutable evidence is never printed or persisted; no global provider/key lookup.
    /// - Dependencies: captured ordered route and quota snapshot.
    package func matches(refs: [InternalModelRef], custom: [CustomProvider], local: [LocalProviderConfig],
                         defaults: UserDefaults, home: URL) -> Bool {
        guard self.defaults === defaults, self.home == home,
              Self.catalogEvidence(custom: custom, local: local) == catalog,
              refs.count == entries.count else { return false }
        return zip(refs, entries).allSatisfy { ref, old in
            Self.sameReference(ref, old.ref)
                && Self.entry(ref, custom: custom, local: local, defaults: defaults).evidence == old.evidence
        }
    }

    /// - Input: model ref supplied by the original InternalModelStore.
    /// - Output: only that model's captured eligible direct route, never a default resolver.
    /// - What: byte-exact identity, refuse an ambiguous duplicate.
    /// - Dependencies: ordered Entries.
    package nonisolated func route(for ref: InternalModelRef) -> SpecPlannerRoute? {
        let matches = entries.filter { Self.sameReference($0.ref, ref) }
        return matches.count == 1 ? matches.first?.route : nil
    }

    /// - Input: the runner's captured request, same owner authorization, optional isolated transport.
    /// - Output: existing text-only direct completion.
    /// - What: preserve former review timeout/quota-gate semantics while passing this
    ///   domain's catalog/defaults and authorization through the final physical POST.
    /// - Dependencies: DirectChatClient, URLSessionDirectChatTransport.
    package func complete(_ request: SpecCompletionRequest,
                          authorizeDispatch: @escaping DirectRequestDispatch.Authorization,
                          transport: (any DirectChatTransport)? = nil) async throws -> String {
        let identity = Self.routeIdentity(request.route)
        guard entries.contains(where: { Self.routeIdentity($0.route) == identity && $0.route != nil }),
              case .openAICompatible(let baseURL, let key, let model, let provider) = request.route
        else { throw CancellationError() }
        let result = try await DirectChatClient.send(baseURL: baseURL, apiKey: key, providerID: provider,
            model: model, messages: request.messages,
            transport: transport ?? URLSessionDirectChatTransport(
                requestTimeout: InternalModelRunner.noAnswerTimeout, resourceTimeout: 600),
            quotaGate: nil, quotaProviders: custom, quotaDefaults: defaults,
            authorizeDispatch: authorizeDispatch, diagnostics: diagnostics)
        return result.content
    }

    /// - Input: exact captured catalog entries; no reads from standard preferences.
    /// - Output: stable in-memory catalog bytes, never emitted.
    /// - What: revoke the review if a provider config changed, including quota configuration.
    /// - Dependencies: Codable provider catalogs.
    private static func catalogEvidence(custom: [CustomProvider], local: [LocalProviderConfig]) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            let a = try encoder.encode(custom)
            let b = try encoder.encode(local)
            return Data(a) + Data([0]) + Data(b)
        } catch { return nil }
    }

    /// - Input: two original model assignments.
    /// - Output: byte-exact provider and model identity.
    /// - What: do not equate distinct stored spellings via Unicode normalization.
    /// - Dependencies: UTF-8.
    private nonisolated static func sameReference(_ a: InternalModelRef, _ b: InternalModelRef) -> Bool {
        a.providerID.utf8.elementsEqual(b.providerID.utf8) && a.modelID.utf8.elementsEqual(b.modelID.utf8)
    }

    /// - Input: optional resolved physical route.
    /// - Output: unambiguous byte vector, kept only in this private route owner.
    /// - What: distinguish nil vs empty credential and provider; no log representation.
    /// - Dependencies: existing SpecPlannerRoute.
    private static func routeIdentity(_ route: SpecPlannerRoute?) -> [Data] {
        guard case .openAICompatible(let url, let key, let model, let provider)? = route else { return [] }
        return [Data(url.utf8), Data([key == nil ? 0 : 1]), Data((key ?? "").utf8),
                Data(model.utf8), Data([provider == nil ? 0 : 1]), Data((provider ?? "").utf8)]
    }

    /// - Input: one model ref plus explicit owner catalog/defaults.
    /// - Output: one eligible retained route and exact current quota/key evidence.
    /// - What: no DatabaseBridge.shared/default key read; custom/direct only.
    /// - Dependencies: InternalModelResolver, QuotaPolicyResolver.
    private static func entry(_ ref: InternalModelRef, custom: [CustomProvider], local: [LocalProviderConfig],
                              defaults: UserDefaults) -> Entry {
        let customs = custom.filter { $0.id == ref.providerID }
        let locals = local.filter { $0.id == ref.providerID }
        guard !ref.modelID.isEmpty, customs.count + locals.count == 1,
              customs.allSatisfy({ $0.id.utf8.elementsEqual(ref.providerID.utf8)
                  && $0.isEnabled && $0.type.supportsDirectAPI && !($0.type == .acp && $0.acpEnabled) }),
              locals.allSatisfy({ $0.id.utf8.elementsEqual(ref.providerID.utf8) && $0.isEnabled && $0.kind.supportsDirectAPI }),
              let route = InternalModelResolver.route(for: ref, customProviders: custom, localProviders: local,
                credentialLookup: { provider in
                    defaults.string(forKey: "api_key_\(provider.id)") ?? (provider.apiKey.isEmpty ? nil : provider.apiKey)
                }),
              case .openAICompatible(let url, let key, let model, let provider) = route
        else { return .init(ref: ref, route: nil, evidence: []) }
        let quota = QuotaPolicyResolver.resolve(baseURL: url, model: model, providerID: provider,
            callerKey: key, providers: custom, defaults: defaults)
        let limits = [quota.limits.provider, quota.limits.model, quota.limits.perKey]
        let policy = limits.map { Data("\($0.requestLimit):\($0.tokenQuota)".utf8) }
        let evidence = routeIdentity(route) + [Data([quota.unavailable ? 1 : 0]),
            Data([quota.primaryKey == nil ? 0 : 1]), Data((quota.primaryKey ?? "").utf8),
            Data([quota.providerID == nil ? 0 : 1]), Data((quota.providerID ?? "").utf8),
            Data(String(quota.pool.count).utf8)] + quota.pool.map { Data($0.utf8) } + policy
        return .init(ref: ref, route: quota.unavailable ? nil : route, evidence: evidence)
    }
}
