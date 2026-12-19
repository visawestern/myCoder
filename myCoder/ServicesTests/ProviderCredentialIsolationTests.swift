import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
import MyCoderTestSupport

@Suite("Direct API credential isolation after provider retirement")
struct ProviderCredentialIsolationTests {
    private let base = "https://provider-fixture.invalid/v1"

    private func provider(_ id: String, type: ProviderType = .openAI, enabled: Bool = true) -> CustomProvider {
        CustomProvider(id: id, name: id, type: type, baseURL: base,
                       apiKey: "fixture-legacy-\(id)", isEnabled: enabled,
                       requestLimitPerMinute: id == "live" ? 17 : 29)
    }

    @Test(arguments: [true, false])
    func sharedEndpointLoadsOnlyActiveAccountAndItsQuota(archiveFirst: Bool) async throws {
        let defaults = TestDefaults("credential-orders")
        let live = provider("live")
        let archive = provider("archive", type: .openCodeZen)
        let disabled = provider("disabled", enabled: false)
        let rows = archiveFirst ? [archive, disabled, live] : [live, disabled, archive]
        for row in rows {
            defaults.set("fixture-saved-\(row.id)", forKey: "api_key_\(row.id)")
            ProviderAPIKeyPoolStore.save(providerID: row.id, pool: ["fixture-pool-\(row.id)"], defaults: defaults)
        }
        let resolution = QuotaPolicyResolver.resolve(baseURL: base, model: "m", providers: rows, defaults: defaults)
        #expect(resolution.providerID == "live")
        #expect(resolution.primaryKey == "fixture-saved-live")
        #expect(resolution.pool == ["fixture-pool-live"])
        #expect(resolution.limits.provider.requestLimit == 17)
        let transport = CapturingCredentialTransport()
        _ = try await DirectChatClient.send(
            baseURL: base, apiKey: nil, providerID: "live", model: "m", messages: [],
            transport: transport, quotaGate: QuotaGate(), quotaProviders: rows, quotaDefaults: defaults
        )
        #expect(await transport.authHeaders() == ["Bearer fixture-saved-live"])
    }

    @Test func absentAmbiguousOrWrongIdentityNeverBorrowsCredentials() async throws {
        let defaults = TestDefaults("credential-isolation")
        let first = provider("live")
        let other = provider("other")
        let transport = CapturingCredentialTransport()
        ProviderAPIKeyPoolStore.save(providerID: first.id, pool: ["fixture-pool-live"], defaults: defaults)
        for test: (id: String?, key: String?, catalog: [CustomProvider]) in [
            (nil, nil, [first, other]), ("missing", nil, [first]),
            ("missing", "fixture-explicit", [first]),
            ("live", "fixture-explicit", [first]), ("live", "", [first])
        ] {
            _ = try await DirectChatClient.send(
                baseURL: base, apiKey: test.key, providerID: test.id, model: "m",
                messages: [], transport: transport, quotaGate: QuotaGate(),
                quotaProviders: test.catalog, quotaDefaults: defaults
            )
        }
        #expect(await transport.authHeaders() == [nil, nil, "Bearer fixture-explicit", "Bearer fixture-explicit", nil])

        var stale = first
        stale.baseURL += "/other"
        let sameIDWrongEndpoint = QuotaPolicyResolver.resolve(
            baseURL: base, model: "m", providerID: "live", providers: [stale, other],
            defaults: defaults
        )
        #expect(sameIDWrongEndpoint.primaryKey == nil && sameIDWrongEndpoint.pool.isEmpty)
        #expect(sameIDWrongEndpoint.providerID == nil)
    }

    @Test func retiredAndDisabledRequestedIDsDoNotInvokeTransport() async {
        let defaults = TestDefaults("credential-unavailable")
        let archive = provider("archive", type: .ollama)
        let disabled = provider("disabled", enabled: false)
        let local = Data(#"[{"id":"local-archive","kind":"openCode","opaque":true}]"#.utf8)
        defaults.set(local, forKey: LocalProviderLogic.storageKey)
        let transport = CapturingCredentialTransport()
        for id in [archive.id, disabled.id, "local-archive", "web:old-login"] {
            await #expect(throws: DirectChatError.provider("The selected provider is unavailable.")) {
                _ = try await DirectChatClient.send(
                    baseURL: base, apiKey: "fixture-explicit", providerID: id, model: "m",
                    messages: [], transport: transport, quotaGate: nil,
                    quotaProviders: [archive, disabled, provider("live")], quotaDefaults: defaults
                )
            }
        }
        #expect(await transport.authHeaders().isEmpty)
        #expect(defaults.data(forKey: LocalProviderLogic.storageKey) == local)
    }

    @Test func mixedSavedCatalogUsesTolerantReadAndKeepsOpaqueArchive() throws {
        let defaults = TestDefaults("credential-catalog")
        let data = Data(#"[false,{"id":"old","type":"OpenCode Zen","opaque":[1,2]}, {"id":"live","name":"Direct","type":"OpenAI Compatible","baseURL":"https://provider-fixture.invalid/v1","apiKey":"fixture-local"}]"#.utf8)
        defaults.set(data, forKey: ProviderAPIKeyPoolStore.providersKey)
        let rows = CustomProviderCatalogStore.load(defaults: defaults)
        #expect(rows.map(\.id) == ["old", "live"])
        #expect(InternalModelResolver.customProviders(defaults: defaults).map(\.id) == ["old", "live"])
        #expect(rows.first?.type.supportsDirectAPI == false)
        let resolved = QuotaPolicyResolver.resolve(baseURL: base, model: "m", providerID: "live",
                                                   providers: rows, defaults: defaults)
        #expect(resolved.primaryKey == "fixture-local")
        #expect(defaults.data(forKey: ProviderAPIKeyPoolStore.providersKey) == data)
    }
}

private actor CapturingCredentialTransport: DirectChatTransport {
    private var seen: [String?] = []

    func authHeaders() -> [String?] { seen }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? {
        Issue.record("Unexpected GET to \(url)")
        return nil
    }

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        seen.append(headers["Authorization"])
        return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#.utf8))
    }
}
