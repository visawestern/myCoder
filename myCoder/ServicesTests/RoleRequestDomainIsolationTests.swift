import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
import MyCoderTestSupport

private actor RoleDomainWire: DirectChatTransport {
    private(set) var headers: [String?] = []

    func get(url: String, headers: [String: String]) async -> (Int, Data)? {
        Issue.record("Unexpected GET")
        return nil
    }

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        self.headers.append(headers["Authorization"])
        return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"fixture answer"},"finish_reason":"stop"}]}"#.utf8))
    }
}

@MainActor
@Suite("Captured role domain retains current owner quota and key health")
struct RoleRequestDomainIsolationTests {
    @Test("Detached requests retain exact preferences owner, never a copied or foreign domain")
    func ownerValuesAcrossActors() async throws {
        let first = TestDefaults("role-domain-first")
        let second = TestDefaults("role-domain-second")
        defer { first.removeDomain(); second.removeDomain() }
        let provider = CustomProvider(id: UUID().uuidString, name: "Fixture", type: .openAI,
            baseURL: "https://role-domain.invalid/v1")
        let primary = "fixture-primary"
        let firstKey = "fixture-first-extra", secondKey = "fixture-second-extra"
        first.set(primary, forKey: "api_key_" + provider.id)
        second.set(primary, forKey: "api_key_" + provider.id)
        ProviderAPIKeyPoolStore.save(providerID: provider.id, pool: [firstKey], defaults: first)
        ProviderAPIKeyPoolStore.save(providerID: provider.id, pool: [secondKey], defaults: second)
        let firstDomain = RoleRequestDomain(defaults: first, credentialLookup: { _ in primary })
        let secondDomain = RoleRequestDomain(defaults: second, credentialLookup: { _ in primary })
        let firstResolved = await Task.detached {
            await firstDomain.resolveQuota(baseURL: provider.baseURL, model: "fixture", providerID: provider.id,
                callerKey: primary, providers: [provider])
        }.value
        let secondResolved = await Task.detached {
            await secondDomain.resolveQuota(baseURL: provider.baseURL, model: "fixture", providerID: provider.id,
                callerKey: primary, providers: [provider])
        }.value
        #expect(firstResolved.pool == [firstKey] && secondResolved.pool == [secondKey])
        #expect(firstResolved.providerID == provider.id && secondResolved.providerID == provider.id)
        #expect(firstResolved.primaryKey == primary && secondResolved.primaryKey == primary)
        ProviderKeyHealthStore.markRejected(providerID: provider.id, key: primary, defaults: first)
        let firstHealth = await Task.detached {
            await firstDomain.eligibleQuotaKeys(providerID: provider.id, primary: primary, pool: [firstKey])
        }.value
        let secondHealth = await Task.detached {
            await secondDomain.eligibleQuotaKeys(providerID: provider.id, primary: primary, pool: [secondKey])
        }.value
        #expect(firstHealth.primary == firstKey && firstHealth.pool == [primary] && firstHealth.deferred == 1)
        #expect(secondHealth.primary == primary && secondHealth.pool == [secondKey] && secondHealth.deferred == 0)
    }

    @Test("Actual role request uses live owning pool after capture and never the second app's pool")
    func physicalRoleUsesOwnerDomain() async throws {
        let own = TestDefaults("role-domain-own")
        let foreign = TestDefaults("role-domain-foreign")
        defer { own.removeDomain(); foreign.removeDomain() }
        let provider = CustomProvider(id: UUID().uuidString, name: "Fixture", type: .openAI,
            baseURL: "https://role-domain.invalid/v1")
        let primary = "fixture-primary", ownKey = "fixture-own-extra", foreignKey = "fixture-foreign-extra"
        let assignment = ModelAssignment(providerID: provider.id, modelID: "fixture")
        own.set(primary, forKey: "api_key_" + provider.id)
        foreign.set(primary, forKey: "api_key_" + provider.id)
        ProviderAPIKeyPoolStore.save(providerID: provider.id, pool: [foreignKey], defaults: foreign)
        let domain = RoleRequestDomain(defaults: own, credentialLookup: { _ in primary },
            diagnostics: .init(isEnabled: { false }, log: { _ in }))
        let context = RoleTransportContext(customProviders: [provider], localProviders: [], serverProviders: [],
            serverConnected: false, serverPort: 1, agentMode: .compose, quotaGate: QuotaGate(), requestDomain: domain)
        // The pool and health change after the transport domain is captured.
        ProviderAPIKeyPoolStore.save(providerID: provider.id, pool: [ownKey], defaults: own)
        ProviderKeyHealthStore.markRejected(providerID: provider.id, key: primary, defaults: own)
        let wire = RoleDomainWire()
        let result = try await RoleRequestExecutor(context: context, directTransport: wire)
            .send(role: .execution, assignment: assignment, input: "Fixture request")
        #expect(result.text == "fixture answer")
        #expect(await wire.headers == ["Bearer " + ownKey])
        #expect(ProviderKeyHealthStore.isEligible(providerID: provider.id, key: primary, defaults: foreign))
    }

    @Test("Explicit role domain controls preflight even when a different fallback domain is supplied")
    func wrongFallbackCannotGrantRoute() async throws {
        let own = TestDefaults("role-domain-disabled")
        let foreign = TestDefaults("role-domain-enabled")
        defer { own.removeDomain(); foreign.removeDomain() }
        let enabled = CustomProvider(id: UUID().uuidString, name: "Fixture", type: .openAI,
            baseURL: "https://role-domain.invalid/v1")
        var disabled = enabled
        disabled.isEnabled = false
        own.set(try JSONEncoder().encode([disabled]), forKey: ProviderAPIKeyPoolStore.providersKey)
        foreign.set(try JSONEncoder().encode([enabled]), forKey: ProviderAPIKeyPoolStore.providersKey)
        let domain = RoleRequestDomain(defaults: own, credentialLookup: { _ in nil },
            diagnostics: .init(isEnabled: { false }, log: { _ in }))
        let wire = RoleDomainWire()
        await #expect(throws: DirectChatError.provider("The selected provider is unavailable.")) {
            _ = try await DirectChatClient.send(baseURL: enabled.baseURL, apiKey: nil,
                providerID: enabled.id, model: "fixture", messages: [], transport: wire, quotaGate: QuotaGate(),
                quotaDefaults: foreign, diagnostics: domain.diagnostics, roleRequestDomain: domain)
        }
        #expect(await wire.headers.isEmpty)
    }
}
