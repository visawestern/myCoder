import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

@MainActor
@Suite("Send routing + direct chat client (empty-response fix)")
struct SendRoutingTests {

    // MARK: - SendRouteResolver

    @Test func openAICompatibleRouteForCustomProvider() {
        let route = SendRouteResolver.route(
            selectedProviderID: "custom-openai-1",
            selectedModel: "gpt-4o",
            serverConnected: false,
            isACP: false,
            customProviders: [CustomProvider(
                id: "custom-openai-1",
                name: "C",
                type: .openAI,
                baseURL: "https://api.example.com/v1"
            )],
            localProviders: [],
            webProviderIDs: [],
            credentialLookup: { _ in nil }
        )
        #expect(route == .openAICompatible(baseURL: "https://api.example.com/v1", apiKey: nil, model: "gpt-4o"))
    }

    @Test(arguments: ["web:kimi", "web:qwen", "web:chatgpt", "web:missing-config"])
    func retiredWebCannotReachAnyReadyEndpoint(_ id: String) {
        #expect(SendRouteResolver.route(selectedProviderID: id, selectedModel: "m",
            serverConnected: true, isACP: true, customProviders: [], localProviders: [],
            serverProviderIDs: [id]) == .none)
        #expect(SendReadinessLogic.connectionValidationError(serverConnected: true,
            selectedProviderID: id, serverProviderIDs: [id]) != nil)
    }

    @Test(arguments: [LocalProviderKind.ollama, .openCode])
    func retiredLocalCannotReachAnyReadyEndpoint(_ kind: LocalProviderKind) {
        for enabled in [false, true] {
            let saved = LocalProviderConfig(id: "existing-local-record", kind: kind, isEnabled: enabled)
            #expect(SendRouteResolver.route(selectedProviderID: saved.id, selectedModel: "m",
                serverConnected: true, isACP: true, customProviders: [], localProviders: [saved],
                serverProviderIDs: [saved.id]) == .none)
        }
    }

    @Test(arguments: [ProviderType.ollama, .openCodeZen])
    func retiredCustomCannotReachAnyReadyEndpoint(_ type: ProviderType) {
        let saved = CustomProvider(id: "existing-custom-record", name: "Old", type: type, baseURL: "https://api.example/v1")
        #expect(SendRouteResolver.route(selectedProviderID: saved.id, selectedModel: "m",
            serverConnected: true, isACP: true, customProviders: [saved], localProviders: [],
            serverProviderIDs: [saved.id]) == .none)
        #expect(SendReadinessLogic.connectionValidationError(serverConnected: true,
            selectedProviderID: saved.id, customProviders: [saved], serverProviderIDs: [saved.id]) != nil)
    }

    @Test func customAPIsAreNotBlockedByHostPortOrModelName() {
        let custom = CustomProvider(id: "deliberate-api", name: "Ollama", type: .openAI,
            baseURL: "http://127.0.0.1:11434/v1", apiKey: "fixture")
        #expect(SendRouteResolver.route(selectedProviderID: custom.id, selectedModel: "opencode",
            serverConnected: false, isACP: false, customProviders: [custom], localProviders: [],
            credentialLookup: { $0.apiKey })
            == .openAICompatible(baseURL: custom.baseURL, apiKey: "fixture", model: "opencode"))
    }

    @Test func unknownIDDoesNotDefaultToConnectedServer() {
        #expect(SendRouteResolver.route(selectedProviderID: "lost-legacy-id", selectedModel: "m",
            serverConnected: true, isACP: false, customProviders: [], localProviders: [],
            serverProviderIDs: ["different-id"]) == .none)
    }

    @Test func strataLocalRoutesToOpenAICompatibleV1() {
        let strata = LocalProviderConfig(kind: .strata, host: "127.0.0.1", port: 8399)
        let route = SendRouteResolver.route(
            selectedProviderID: strata.id, selectedModel: "m",
            serverConnected: false, isACP: false,
            customProviders: [], localProviders: [strata], webProviderIDs: []
        )
        #expect(route == .openAICompatible(baseURL: "http://127.0.0.1:8399/v1", apiKey: nil, model: "m"))
    }

    @Test func customProviderRoutesToOpenAICompatible() {
        let custom = CustomProvider(id: "c1", name: "My", type: .openAI,
                                    baseURL: "https://api.x.ai/v1", apiKey: "k", models: ["m"])
        let route = SendRouteResolver.route(
            selectedProviderID: "c1", selectedModel: "m",
            serverConnected: false, isACP: false,
            customProviders: [custom], localProviders: [], webProviderIDs: [],
            credentialLookup: { $0.apiKey }
        )
        #expect(route == .openAICompatible(baseURL: "https://api.x.ai/v1", apiKey: "k", model: "m"))
    }

    // MARK: - ARCH-04: stripped in-memory keys resolve through the explicit store.

    @Test func customProviderWithUserDefaultsOnlyKeyStillRoutesWithKey() throws {
        // Preserve the original ARCH-04 behavior, but use actual separate synthetic
        // SQL owners rather than overwriting/deleting a fixed ID in standard defaults.
        let owner = try OwnedProviderCredentialFixture()
        let other = try OwnedProviderCredentialFixture()
        let id = "fixture-provider-route-" + UUID().uuidString
        let stripped = CustomProvider(id: id, name: "KC", type: .openAI,
                                      baseURL: "https://fixture.invalid/v1", apiKey: "", models: ["m"])
        owner.bridge.saveProviderAPIKey(providerId: id, apiKey: "synthetic-owner-key")
        func route(_ bridge: DatabaseBridge) -> SendRoute {
            SendRouteResolver.route(selectedProviderID: id, selectedModel: "m",
                serverConnected: false, isACP: false, customProviders: [stripped], localProviders: [],
                credentialLookup: { $0.getSecureAPIKey(in: bridge) })
        }
        #expect(route(owner.bridge) == .openAICompatible(baseURL: stripped.baseURL, apiKey: "synthetic-owner-key", model: "m"))
        #expect(route(other.bridge) == .openAICompatible(baseURL: stripped.baseURL, apiKey: nil, model: "m"))
        other.bridge.saveProviderAPIKey(providerId: id, apiKey: "synthetic-other-key")
        #expect(route(other.bridge) == .openAICompatible(baseURL: stripped.baseURL, apiKey: "synthetic-other-key", model: "m"))
        owner.bridge.deleteProviderAPIKey(providerId: id)
        #expect(route(owner.bridge) == .openAICompatible(baseURL: stripped.baseURL, apiKey: nil, model: "m"))
        #expect(route(other.bridge) == .openAICompatible(baseURL: stripped.baseURL, apiKey: "synthetic-other-key", model: "m"))
        var inline = stripped
        inline.apiKey = "synthetic-inline-fallback"
        #expect(inline.getSecureAPIKey(in: owner.bridge) == "synthetic-inline-fallback")
        owner.database.disconnectForReset()
        #expect(inline.getSecureAPIKey(in: owner.bridge) == nil)
        // An explicitly passed legacy-only bridge must refuse before reading the global store.
        let unbound = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: FileManager.default.temporaryDirectory)
        #expect(inline.getSecureAPIKey(in: unbound) == nil)
        #expect(route(other.bridge) == .openAICompatible(baseURL: stripped.baseURL, apiKey: "synthetic-other-key", model: "m"))
    }

    @Test func acpTakesPriorityWhenFlagged() {
        let route = SendRouteResolver.route(
            selectedProviderID: "acp1", selectedModel: "m",
            serverConnected: false, isACP: true,
            customProviders: [], localProviders: [], webProviderIDs: []
        )
        #expect(route == .acp)
    }

    @Test func serverConnectedFallsBackToMimoServe() {
        let route = SendRouteResolver.route(
            selectedProviderID: "srv", selectedModel: "m",
            serverConnected: true, isACP: false,
            customProviders: [], localProviders: [], serverProviderIDs: ["srv"]
        )
        #expect(route == .mimoServe)
    }

    @Test func nothingSelectedIsNone() {
        let route = SendRouteResolver.route(
            selectedProviderID: "", selectedModel: "", serverConnected: false, isACP: false,
            customProviders: [], localProviders: [], webProviderIDs: []
        )
        #expect(route == .none)
        #expect(!SendRouteResolver.requiresServer(.none))
        #expect(SendRouteResolver.requiresServer(.mimoServe))
    }

    // MARK: - DirectChatClient body + parsing

    @Test func requestBodyIncludesModelAndMessages() {
        let body = DirectChatClient.requestBody(
            model: "gpt-4o",
            messages: [DirectChatMessage(role: "user", content: "hi")]
        )
        #expect(body["model"]?.stringValue == "gpt-4o")
        let msgs = body["messages"]?.arrayValue
        #expect(msgs?.first?["role"]?.stringValue == "user")
        #expect(msgs?.first?["content"]?.stringValue == "hi")
    }

    @Test func requestBodyIncludesCustomParams() {
        let body = DirectChatClient.requestBody(
            model: "m", messages: [], parameters: ModelCallParameters(temperature: 0.3, maxTokens: 512)
        )
        #expect(body["temperature"]?.doubleValue == 0.3)
        #expect(body["max_tokens"]?.intValue == 512)
    }

    @Test func parsesOpenAIResponse() {
        let data = Data(#"{"choices":[{"message":{"role":"assistant","content":"hello"}}]}"#.utf8)
        #expect(DirectChatClient.parseResponseText(data) == "hello")
    }

    @Test func parsesOllamaResponse() {
        let data = Data(#"{"message":{"role":"assistant","content":"hi there"}}"#.utf8)
        #expect(DirectChatClient.parseResponseText(data) == "hi there")
    }

    @Test func messagesComposeSystemAndUser() {
        let msgs = DirectChatClient.messages(systemPrompt: "be brief", userText: "hello")
        #expect(msgs.count == 2)
        #expect(msgs[0].role == "system")
        #expect(msgs[1].role == "user")
    }

    // MARK: - DirectChatClient send (scripted transport, no network)

    private struct ScriptedTransport: DirectChatTransport {
        let status: Int
        let body: Data
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? { (status, self.body) }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    @Test func sendReturnsAssistantText() async throws {
        let t = ScriptedTransport(status: 200, body: Data(#"{"choices":[{"message":{"content":"answer"}}]}"#.utf8))
        let result = try await DirectChatClient.send(
            baseURL: "http://localhost:11434/v1", apiKey: nil, model: "m",
            messages: [DirectChatMessage(role: "user", content: "q")], transport: t,
            quotaGate: nil, quotaProviders: [],
            diagnostics: .init(isEnabled: { false }, log: { _ in })
        )
        #expect(result.content == "answer")
        #expect(result.usage == nil)
    }

    @Test func sendThrowsOnHTTPError() async {
        let t = ScriptedTransport(status: 500, body: Data("boom".utf8))
        await #expect(throws: DirectChatError.self) {
            try await DirectChatClient.send(
                baseURL: "http://x/v1", apiKey: nil, model: "m",
                messages: [], transport: t,
                quotaGate: nil, quotaProviders: [],
                diagnostics: .init(isEnabled: { false }, log: { _ in })
            )
        }
    }

    // Audit P5: errors must produce useful user-facing text (not generic).
    @Test func errorDescriptionsAreInformative() {
        #expect(DirectChatError.http(status: 500, body: "boom").errorDescription?.contains("500") == true)
        #expect(DirectChatError.http(status: 500, body: "boom").errorDescription?.contains("boom") == true)
        #expect(DirectChatError.transport("refused").errorDescription?.contains("refused") == true)
        #expect(DirectChatError.decode.errorDescription?.isEmpty == false)
    }
}
