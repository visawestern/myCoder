import Testing
import Foundation
@testable import MyCoderCore
import MyCoderTestSupport

@MainActor
@Suite("Local provider config + unified providers logic (plan Раздел 1)")
struct LocalProviderConfigTests {

    @Test func kindDefaults() {
        #expect(LocalProviderKind.selectableKinds == [.strata])
        #expect(LocalProviderKind.ollama.defaultPort == 11434)
        #expect(LocalProviderKind.openCode.defaultPort == 4096)
        #expect(LocalProviderKind.strata.defaultPort == 8399)
        #expect(LocalProviderKind.ollama.healthPath.isEmpty)
        #expect(LocalProviderKind.strata.healthPath == "/v1/models")
    }

    @Test func configUsesKindDefaults() {
        // Every local provider is reached over HTTP only — no CLI, no exec path.
        let ollama = LocalProviderConfig(kind: .ollama)
        #expect(ollama.port == 11434)
        #expect(ollama.serveBaseURL == "http://127.0.0.1:11434")
        #expect(!ollama.kind.supportsDirectAPI)

        let strata = LocalProviderConfig(kind: .strata)
        #expect(strata.port == 8399)
        #expect(strata.healthURL == "http://127.0.0.1:8399/v1/models")
        #expect(strata.displayName == "STRATA")
    }

    @Test func customLocalNameOverridesKindName() {
        let custom = LocalProviderConfig(kind: .ollama, name: "Home Ollama")
        #expect(custom.displayName == "Home Ollama")
        #expect(LocalProviderConfig(kind: .ollama, name: "   ").displayName == "Ollama")
    }

    @Test func persistenceRoundTrip() {
        let defaults = TestDefaults("test-local-providers")
        let providers = [LocalProviderConfig(kind: .ollama), LocalProviderConfig(kind: .strata)]
        LocalProviderLogic.save(providers, defaults: defaults)
        let loaded = LocalProviderLogic.load(defaults: defaults)
        #expect(loaded.count == 2)
        #expect(loaded.contains { $0.kind == .ollama })
        #expect(loaded.contains { $0.kind == .strata })
    }

    @Test func loadDropsRemovedLegacyKindsWithoutWipingOthers() throws {
        let defaults = TestDefaults("test-local-legacy")
        let legacy = """
        [
          {"id":"legacy","kind":"localAgent","host":"127.0.0.1","port":4096,"isEnabled":true,"models":["m"],"username":""},
          {"id":"keep","kind":"ollama","host":"127.0.0.1","port":11434,"isEnabled":true,"models":["llama3"],"username":""}
        ]
        """
        defaults.set(Data(legacy.utf8), forKey: LocalProviderLogic.storageKey)
        let loaded = LocalProviderLogic.load(defaults: defaults)
        #expect(loaded.count == 1)
        #expect(loaded.first?.kind == .ollama)
        #expect(defaults.data(forKey: LocalProviderLogic.storageKey) == Data(legacy.utf8))
    }

    @Test func providerOptionsIncludeOnlyEnabledLocals() {
        let providers = [
            LocalProviderConfig(kind: .ollama, isEnabled: true),
            LocalProviderConfig(kind: .openCode, isEnabled: false),
            LocalProviderConfig(kind: .strata, isEnabled: true)
        ]
        let options = LocalProviderLogic.providerOptions(from: providers)
        #expect(options.count == 1)
        #expect(options.first?.name == "STRATA")
        #expect(options.first?.isCustom == true)
    }

    @Test func configRoundTripsThroughCodable() throws {
        let cfg = LocalProviderConfig(kind: .openCode, port: 5000, openCodeProviderID: "ollama-gemma-cloud")
        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(LocalProviderConfig.self, from: data)
        #expect(decoded == cfg)
        #expect(decoded.openCodeProviderID == "ollama-gemma-cloud")
    }

    @Test func legacyConfigDefaultsToBuiltInOpenCodeProvider() throws {
        let json = #"{"id":"old","kind":"openCode","host":"127.0.0.1","port":4096,"isEnabled":true,"models":["m"],"username":""}"#
        let decoded = try JSONDecoder().decode(LocalProviderConfig.self, from: json.data(using: .utf8)!)
        #expect(decoded.openCodeProviderID == "opencode")
        #expect(decoded.name == nil)
    }

    @Test func refreshReconcileKeepsValidSelection() {
        #expect(LocalModelRefreshLogic.reconcile(current: "big-pickle", fresh: ["big-pickle", "x-free"]) == "big-pickle")
    }

    @Test func refreshReconcileFallsBackToFirst() {
        #expect(LocalModelRefreshLogic.reconcile(current: "gone", fresh: ["a-free", "b-free"]) == "a-free")
    }

    @Test func refreshReconcileNeverWipesOnFailure() {
        #expect(LocalModelRefreshLogic.reconcile(current: "big-pickle", fresh: []) == "big-pickle")
        #expect(LocalModelRefreshLogic.reconcile(current: "", fresh: []) == "")
    }

    @Test func refreshReconcileFillsEmptySelection() {
        #expect(LocalModelRefreshLogic.reconcile(current: "", fresh: ["a-free"]) == "a-free")
    }


}
