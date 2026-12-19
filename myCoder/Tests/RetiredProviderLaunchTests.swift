import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Provider retirement at application launch", .serialized)
struct RetiredProviderLaunchTests {
    @Test func markerlessLaunchAndChatRestoreNeverEraseOrRedirect() throws {
        let defaults = TestDefaults("retirement-launch")
        let catalog = Data(#"[{"id":"archive","name":"Saved","type":"OpenCode Zen","opaque":{"v":71}},{"id":"live","name":"Direct","type":"OpenAI Compatible","baseURL":"https://unused.invalid","isEnabled":false}]"#.utf8)
        let web = Data(#"[{"id":"previous","opaque":[1,2,3]}]"#.utf8)
        let local = Data(#"[{"id":"prev-local","kind":"ollama","host":"unused.invalid","port":42,"opaque":2}]"#.utf8)
        let data = ["com.mycoder.customProviders": catalog, "com.mycoder.webProviders": web,
                    LocalProviderLogic.storageKey: local]
        for (key, value) in data { defaults.set(value, forKey: key) }
        let stored = ["com.mycoder.selectedProviderID": "archive", "com.mycoder.selectedModel": "old-model",
                      "com.mycoder.preferredProviderID": "live", "api_key_live": "fixture-not-a-key",
                      "secret_local-provider-password-prev-local": "fixture-opaque", "encrypted_fixture": "sentinel"]
        for (key, value) in stored { defaults.set(value, forKey: key) }
        #expect(defaults.object(forKey: "com.mycoder.providerCleanSlate.v1") == nil)
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        // A catalog containing the very same ID must not turn the retired provider into a fallback.
        state.serverProviders = [MimoProviderResponse(id: "archive", name: "Collision", models: [:]),
                                 MimoProviderResponse(id: "alternate", name: "Available", models: [:])]
        state.validateAndReconcileSelections()
        #expect(state.selectedProviderID == "archive")
        #expect(state.selectedModel == "old-model")
        #expect(!state.selectedProviderConnected)
        #expect(!state.providerOptions.contains { $0.id == "archive" })
        #expect(state.providerOptions.contains { $0.id == "alternate" })

        var previous = ChatSession(title: "Archived history")
        previous.providerID = "prev-local"
        previous.modelID = "archived-model"
        state.restoreSelection(for: previous)
        state.validateAndReconcileSelections()
        state.selectModel("")
        #expect(state.selectedProviderID == "prev-local")
        #expect(state.selectedModel == "archived-model")
        #expect(!state.selectedProviderConnected)
        for (key, value) in data { #expect(defaults.data(forKey: key) == value) }
        for (key, value) in stored { #expect(defaults.string(forKey: key) == value) }
        #expect(defaults.object(forKey: "com.mycoder.providerCleanSlate.v1") == nil)
    }

    @Test func freshInstallHasNoImplicitAccount() {
        let defaults = TestDefaults("retirement-empty-launch")
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        #expect(state.selectedProviderID.isEmpty)
        #expect(state.selectedModel.isEmpty)
        #expect(state.providerOptions.isEmpty)
        #expect(defaults.object(forKey: "com.mycoder.providerCleanSlate.v1") == nil)
    }
}
