import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Provider selection and resolution logic")
struct ProviderSelectionLogicTests {

    func makeProvider(
        id: String = "mimo",
        models: [String: MimoProviderModel] = [:]
    ) -> MimoProviderResponse {
        MimoProviderResponse(id: id, name: id.capitalized, models: models)
    }

    func makeModel(
        id: String,
        capabilities: MimoModelCapabilities? = nil
    ) -> MimoProviderModel {
        MimoProviderModel(id: id, capabilities: capabilities)
    }

    // MARK: - ProviderSettingsLogic.resolveProviderID

    @Test("resolveProviderID returns selected provider when it contains the model")
    func resolveProviderIDUsesSelected() {
        let provider = makeProvider(id: "mimo", models: [
            "mycoder-auto-free": makeModel(id: "mycoder-auto-free")
        ])
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "mycoder-auto-free",
            selectedProviderID: "mimo",
            in: [provider],
            customProviders: []
        )
        #expect(result == "mimo")
    }

    @Test("resolveProviderID falls back to server provider when selected does not contain model")
    func resolveProviderIDFallsBackToServer() {
        let providerA = makeProvider(id: "provider-a", models: [
            "model-x": makeModel(id: "model-x")
        ])
        let providerB = makeProvider(id: "provider-b", models: [
            "model-y": makeModel(id: "model-y")
        ])
        // Selected is provider-b, model is only in provider-a
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "model-x",
            selectedProviderID: "provider-b",
            in: [providerA, providerB],
            customProviders: []
        )
        #expect(result == "provider-a")
    }

    @Test("resolveProviderID falls back to custom provider when server has no match")
    func resolveProviderIDFallsBackToCustom() {
        let custom = CustomProvider(
            id: "my-local", name: "Local", type: .openAI, baseURL: "http://localhost:11434",
            models: ["local-model"], supportsTools: true
        )
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "local-model",
            selectedProviderID: "",
            in: [],
            customProviders: [custom]
        )
        #expect(result == "my-local")
    }

    @Test("resolveProviderID returns nil when modelID is empty")
    func resolveProviderIDEmptyModel() {
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "",
            selectedProviderID: "mimo",
            in: [],
            customProviders: []
        )
        #expect(result == nil)
    }

    @Test("resolveProviderID returns nil when no provider has the model")
    func resolveProviderIDNoMatch() {
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "unknown-model",
            selectedProviderID: "",
            in: [],
            customProviders: []
        )
        #expect(result == nil)
    }

    // MARK: - ProviderSelectionLogic.cascade

    @Test("Cascade keeps current model when new provider contains it")
    func cascadeKeepsCurrentModel() {
        let provider = makeProvider(id: "mimo", models: [
            "mycoder-auto-free": makeModel(id: "mycoder-auto-free"),
            "other-model": makeModel(id: "other-model")
        ])
        let result = ProviderSelectionLogic.cascade(
            to: "mimo",
            currentModelID: "mycoder-auto-free",
            currentVariant: nil,
            serverProviders: [provider],
            customProviders: []
        )
        #expect(result.providerID == "mimo")
        #expect(result.modelID == "mycoder-auto-free")
    }

    @Test("Cascade selects default model when current model is not in new provider")
    func cascadeSelectsDefault() {
        let providerA = makeProvider(id: "provider-a", models: [
            "model-a": makeModel(id: "model-a")
        ])
        let providerB = makeProvider(id: "provider-b", models: [
            "mycoder-auto-free": makeModel(id: "mycoder-auto-free"),
            "model-b": makeModel(id: "model-b")
        ])
        let result = ProviderSelectionLogic.cascade(
            to: "provider-b",
            currentModelID: "model-a",
            currentVariant: nil,
            serverProviders: [providerA, providerB],
            customProviders: []
        )
        #expect(result.providerID == "provider-b")
        #expect(result.modelID == "model-b")
    }

    @Test("Cascade picks first model when no default exists and current is absent")
    func cascadePicksFirstModel() {
        let provider = makeProvider(id: "new-provider", models: [
            "alpha": makeModel(id: "alpha"),
            "beta": makeModel(id: "beta")
        ])
        let result = ProviderSelectionLogic.cascade(
            to: "new-provider",
            currentModelID: "unknown",
            currentVariant: nil,
            serverProviders: [provider],
            customProviders: []
        )
        #expect(result.providerID == "new-provider")
        #expect(result.modelID == "alpha") // First sorted: "alpha" < "beta"
    }

    @Test("Cascade returns empty modelID when provider has no models")
    func cascadeEmptyModels() {
        let provider = makeProvider(id: "empty-provider", models: [:])
        let result = ProviderSelectionLogic.cascade(
            to: "empty-provider",
            currentModelID: "anything",
            currentVariant: nil,
            serverProviders: [provider],
            customProviders: []
        )
        #expect(result.providerID == "empty-provider")
        #expect(result.modelID == "")
    }

    // MARK: - ProviderSettingsLogic.isCustomProvider

    @Test("isCustomProvider returns true for custom provider ID")
    func isCustomProviderTrue() {
        let custom = CustomProvider(id: "my-custom", name: "Custom", type: .openAI, baseURL: "http://localhost")
        #expect(ProviderSettingsLogic.isCustomProvider("my-custom", customProviders: [custom]))
    }

    @Test("isCustomProvider returns false for non-custom provider ID")
    func isCustomProviderFalse() {
        let custom = CustomProvider(id: "my-custom", name: "Custom", type: .openAI, baseURL: "http://localhost")
        #expect(!ProviderSettingsLogic.isCustomProvider("server-provider", customProviders: [custom]))
    }

    // MARK: - ProviderSettingsLogic.supportsReasoning

    @Test("supportsReasoning returns true when capabilities.reasoning is true")
    func supportsReasoningTrue() {
        let model = makeModel(id: "reason-model", capabilities: MimoModelCapabilities(reasoning: true))
        let provider = makeProvider(models: ["reason-model": model])
        #expect(ProviderSettingsLogic.supportsReasoning(for: "reason-model", in: [provider]))
    }

    @Test("supportsReasoning returns false when capabilities.reasoning is false")
    func supportsReasoningFalse() {
        let model = makeModel(id: "no-reason-model", capabilities: MimoModelCapabilities(reasoning: false))
        let provider = makeProvider(models: ["no-reason-model": model])
        #expect(!ProviderSettingsLogic.supportsReasoning(for: "no-reason-model", in: [provider]))
    }

    @Test("supportsReasoning returns false for custom providers")
    func supportsReasoningCustomProvider() {
        let custom = CustomProvider(id: "custom", name: "Custom", type: .openAI, baseURL: "http://localhost")
        #expect(!ProviderSettingsLogic.supportsReasoning(
            for: "some-model", in: [], providerID: "custom", customProviders: [custom]
        ))
    }

    // MARK: - ProviderSettingsLogic.supportsToolcall

    @Test("supportsToolcall returns custom provider supportsTools value")
    func supportsToolcallCustomProvider() {
        let custom = CustomProvider(
            id: "custom", name: "Custom", type: .openAI, baseURL: "http://localhost",
            supportsTools: false
        )
        #expect(!ProviderSettingsLogic.supportsToolcall(
            for: "some-model", providerID: "custom", in: [], customProviders: [custom]
        ))
    }

    @Test("supportsToolcall returns true when capabilities is nil (default)")
    func supportsToolcallDefaultTrue() {
        let model = makeModel(id: "default-model")
        let provider = makeProvider(models: ["default-model": model])
        #expect(ProviderSettingsLogic.supportsToolcall(
            for: "default-model", providerID: nil, in: [provider], customProviders: []
        ))
    }

    @Test("supportsToolcall returns false when toolcall is explicitly false")
    func supportsToolcallExplicitFalse() {
        let model = makeModel(id: "no-tool-model", capabilities: MimoModelCapabilities(toolcall: false))
        let provider = makeProvider(models: ["no-tool-model": model])
        #expect(!ProviderSettingsLogic.supportsToolcall(
            for: "no-tool-model", providerID: nil, in: [provider], customProviders: []
        ))
    }

    // MARK: - ProviderSettingsLogic.allProviderOptions

    @Test("allProviderOptions includes server and enabled custom providers")
    func allProviderOptions() {
        let server = makeProvider(id: "server-provider")
        let custom = CustomProvider(id: "custom", name: "My Custom", type: .openAI, baseURL: "http://localhost", isEnabled: true)
        let options = ProviderSettingsLogic.allProviderOptions(serverProviders: [server], customProviders: [custom])
        #expect(options.count == 2)
        #expect(options.contains(where: { $0.id == "server-provider" && !$0.isCustom }))
        #expect(options.contains(where: { $0.id == "custom" && $0.isCustom }))
    }

    @Test("allProviderOptions excludes disabled custom providers")
    func allProviderOptionsExcludesDisabled() {
        let custom = CustomProvider(id: "custom", name: "Disabled", type: .openAI, baseURL: "http://localhost", isEnabled: false)
        let options = ProviderSettingsLogic.allProviderOptions(serverProviders: [], customProviders: [custom])
        #expect(options.isEmpty)
    }
}

// MARK: - INP-10: SendReadinessLogic

@MainActor
@Suite("SendReadinessLogic")
struct SendReadinessLogicTests {
    private static let serveProviderID = "fixture-serve"
    private static let serveCatalog = [serveProviderID]

    // MARK: - connectionValidationError

    @Test("connectionValidationError accepts a registered provider on connected Serve")
    func connectionValidServerConnected() {
        let error = SendReadinessLogic.connectionValidationError(
            serverConnected: true, selectedProviderID: Self.serveProviderID, serverProviderIDs: Self.serveCatalog
        )
        #expect(error == nil)
    }

    @Test("Serve connection alone does not make an unregistered provider ready")
    func connectionErrorConnectedUnregisteredProvider() {
        let error = SendReadinessLogic.connectionValidationError(
            serverConnected: true, selectedProviderID: "not-in-catalog", serverProviderIDs: Self.serveCatalog
        )
        #expect(error != nil)
    }

    @Test("connectionValidationError returns error when server is disconnected with no provider")
    func connectionErrorDisconnectedNoProvider() {
        let error = SendReadinessLogic.connectionValidationError(
            serverConnected: false, selectedProviderID: "", customProviders: []
        )
        #expect(error != nil)
        #expect(error == "No provider is ready. Select a configured API provider before sending.")
    }

    @Test("connectionValidationError nil when custom provider does not require API key")
    func connectionValidCustomProviderNoAPIKey() {
        let custom = CustomProvider(
            id: "local-llm", name: "Local", type: .openAI, baseURL: "http://localhost:8080/v1",
            apiKey: "", isEnabled: true, requiresAPIKey: false
        )
        let error = SendReadinessLogic.connectionValidationError(
            serverConnected: false, selectedProviderID: "local-llm", customProviders: [custom]
        )
        #expect(error == nil)
    }

    @Test("connectionValidationError returns error when custom provider requires API key and server is disconnected")
    func connectionErrorCustomProviderRequiresAPIKey() {
        let custom = CustomProvider(
            id: "remote-llm", name: "Remote", type: .openAI, baseURL: "https://api.example.com",
            apiKey: "", isEnabled: true, requiresAPIKey: true
        )
        let error = SendReadinessLogic.connectionValidationError(
            serverConnected: false, selectedProviderID: "remote-llm", customProviders: [custom]
        )
        #expect(error != nil)
    }

    @Test("connectionValidationError returns error when custom provider is disabled")
    func connectionErrorCustomProviderDisabled() {
        let custom = CustomProvider(
            id: "disabled-llm", name: "Disabled", type: .openAI, baseURL: "http://localhost",
            apiKey: "", isEnabled: false, requiresAPIKey: false
        )
        let error = SendReadinessLogic.connectionValidationError(
            serverConnected: false, selectedProviderID: "disabled-llm", customProviders: [custom]
        )
        #expect(error != nil)
    }

    @Test("connectionValidationError returns error when selectedProviderID does not match any custom provider")
    func connectionErrorProviderIDNotFound() {
        let error = SendReadinessLogic.connectionValidationError(
            serverConnected: false, selectedProviderID: "nonexistent", customProviders: []
        )
        #expect(error != nil)
    }

    // MARK: - sendValidationError

    @Test("sendValidationError nil when model and provider are valid")
    func sendValid() {
        let error = SendReadinessLogic.sendValidationError(modelID: "gpt-4", providerID: "openai")
        #expect(error == nil)
    }

    @Test("sendValidationError returns error when model is empty")
    func sendErrorEmptyModel() {
        let error = SendReadinessLogic.sendValidationError(modelID: "  ", providerID: "openai")
        #expect(error == "Select a model before sending.")
    }

    @Test("sendValidationError returns error when model is only whitespace")
    func sendErrorWhitespaceModel() {
        let error = SendReadinessLogic.sendValidationError(modelID: "   \n  ", providerID: "openai")
        #expect(error == "Select a model before sending.")
    }

    @Test("sendValidationError returns error when providerID is nil")
    func sendErrorNilProvider() {
        let error = SendReadinessLogic.sendValidationError(modelID: "gpt-4", providerID: nil)
        #expect(error == "Select a provider for this model.")
    }

    @Test("sendValidationError returns error when providerID is empty")
    func sendErrorEmptyProvider() {
        let error = SendReadinessLogic.sendValidationError(modelID: "gpt-4", providerID: "")
        #expect(error == "Select a provider for this model.")
    }

    @Test("sendValidationError returns error when providerID is only whitespace")
    func sendErrorWhitespaceProvider() {
        let error = SendReadinessLogic.sendValidationError(modelID: "gpt-4", providerID: "  \n  ")
        #expect(error == "Select a provider for this model.")
    }

    // MARK: - canSendMessage

    @Test("canSendMessage true when all conditions are met")
    func canSendAllValid() {
        let result = SendReadinessLogic.canSendMessage(
            text: "Hello",
            images: [],
            files: [],
            modelID: "gpt-4",
            providerID: Self.serveProviderID,
            serverConnected: true,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(result)
    }

    @Test("canSendMessage false when text is empty and no attachments")
    func canSendEmptyTextNoAttachments() {
        let result = SendReadinessLogic.canSendMessage(
            text: "",
            images: [],
            files: [],
            modelID: "gpt-4",
            providerID: Self.serveProviderID,
            serverConnected: true,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(!result)
    }

    @Test("canSendMessage true when text is empty but has images")
    func canSendWithImages() {
        let images = [ClipboardImage(base64: "iVBORw0KGgo=", mimeType: "image/png")]
        let result = SendReadinessLogic.canSendMessage(
            text: "",
            images: images,
            files: [],
            modelID: "gpt-4",
            providerID: Self.serveProviderID,
            serverConnected: true,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(result)
    }

    @Test("canSendMessage true when text is empty but has files")
    func canSendWithFiles() {
        let files = [FileInfo(name: "test.txt", type: .swift)]
        let result = SendReadinessLogic.canSendMessage(
            text: "",
            images: [],
            files: files,
            modelID: "gpt-4",
            providerID: Self.serveProviderID,
            serverConnected: true,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(result)
    }

    @Test("canSendMessage false when model is empty")
    func canSendNoModel() {
        let result = SendReadinessLogic.canSendMessage(
            text: "Hello",
            images: [],
            files: [],
            modelID: "",
            providerID: Self.serveProviderID,
            serverConnected: true,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(!result)
    }

    @Test("canSendMessage false when provider is nil")
    func canSendNoProvider() {
        let result = SendReadinessLogic.canSendMessage(
            text: "Hello",
            images: [],
            files: [],
            modelID: "gpt-4",
            providerID: nil,
            serverConnected: true,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(!result)
    }

    @Test("canSendMessage false for a registered Serve provider when Serve is disconnected")
    func canSendServerDisconnected() {
        let result = SendReadinessLogic.canSendMessage(
            text: "Hello",
            images: [],
            files: [],
            modelID: "gpt-4",
            providerID: Self.serveProviderID,
            serverConnected: false,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(!result)
    }

    @Test("canSendMessage true with custom provider that does not require API key and server is disconnected")
    func canSendCustomProviderNoAPIKey() {
        let custom = CustomProvider(
            id: "local", name: "Local", type: .openAI, baseURL: "http://localhost",
            isEnabled: true, requiresAPIKey: false
        )
        let result = SendReadinessLogic.canSendMessage(
            text: "Hello",
            images: [],
            files: [],
            modelID: "local-model",
            providerID: "local",
            serverConnected: false,
            customProviders: [custom]
        )
        #expect(result)
    }

    @Test("A saved Ollama or OpenCode type cannot send even if its ID is in the connected Serve catalog",
          arguments: [ProviderType.ollama, .openCodeZen])
    func cannotSendWithRetiredCustomType(_ type: ProviderType) {
        let archived = CustomProvider(
            id: Self.serveProviderID, name: "Saved provider", type: type,
            baseURL: "https://fixture.example.test/v1", isEnabled: true, requiresAPIKey: false
        )
        #expect(!SendReadinessLogic.canSendMessage(
            text: "Hello", images: [], files: [], modelID: "fixture-model",
            providerID: archived.id, serverConnected: true,
            customProviders: [archived], serverProviderIDs: Self.serveCatalog
        ))
    }

    @Test("Old web readiness flags cannot approve a saved web model route")
    func cannotSendWithRetiredWebRoute() {
        let retiredID = "web:fixture"
        #expect(!SendReadinessLogic.canSendMessage(
            text: "Hello", images: [], files: [], modelID: "fixture-model",
            providerID: retiredID, serverConnected: true,
            webProviderIDs: ["fixture"], serverProviderIDs: [retiredID], webConnected: true
        ))
    }

    @Test("canSendMessage false when everything else is valid but text is whitespace only")
    func canSendWhitespaceOnly() {
        let result = SendReadinessLogic.canSendMessage(
            text: "   \n  ",
            images: [],
            files: [],
            modelID: "gpt-4",
            providerID: Self.serveProviderID,
            serverConnected: true,
            serverProviderIDs: Self.serveCatalog
        )
        #expect(!result)
    }

    @Test("canSendMessage false when server disconnected and custom provider is disabled")
    func canSendDisabledCustomProvider() {
        let custom = CustomProvider(
            id: "local", name: "Local", type: .openAI, baseURL: "http://localhost",
            isEnabled: false, requiresAPIKey: false
        )
        let result = SendReadinessLogic.canSendMessage(
            text: "Hello",
            images: [],
            files: [],
            modelID: "local-model",
            providerID: "local",
            serverConnected: false,
            customProviders: [custom]
        )
        #expect(!result)
    }
}

// MARK: - INP-04: AccessLevelPermissionLogic
