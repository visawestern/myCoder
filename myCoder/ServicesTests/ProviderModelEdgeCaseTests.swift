import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

// MARK: - Provider & Model Edge Case Tests
// Tests that verify every capability gate, provider selection, variant logic,
// context window display, and error handling for ALL edge cases

@MainActor
@Suite("Provider & Model Edge Cases")
struct ProviderModelEdgeCaseTests {

    // MARK: - Helper: Build providers with specific capabilities

    func makeProvider(
        id: String = "test-provider",
        name: String = "Test Provider",
        models: [String: MimoProviderModel] = [:]
    ) -> MimoProviderResponse {
        MimoProviderResponse(id: id, name: name, models: models)
    }

    func makeModel(
        id: String = "test-model",
        name: String? = nil,
        reasoning: Bool? = nil,
        toolcall: Bool? = nil,
        plan: Bool? = nil,
        variants: [String: MimoModelVariant]? = nil,
        context: Int? = nil,
        output: Int? = nil
    ) -> MimoProviderModel {
        let caps: MimoModelCapabilities?
        if reasoning != nil || toolcall != nil || plan != nil {
            caps = MimoModelCapabilities(reasoning: reasoning, toolcall: toolcall, plan: plan)
        } else {
            caps = nil
        }
        let limit: MimoModelLimit?
        if context != nil || output != nil {
            limit = MimoModelLimit(context: context, output: output)
        } else {
            limit = nil
        }
        return MimoProviderModel(
            id: id,
            name: name,
            capabilities: caps,
            variants: variants,
            limit: limit
        )
    }

    // MARK: - 1. Capability Gates: nil/edge cases

    @Test("supportsReasoning returns false when capabilities is nil")
    func supportsReasoningNilCapabilities() {
        let model = makeModel(id: "plain-model")
        let provider = makeProvider(models: ["plain-model": model])
        let result = ProviderSettingsLogic.supportsReasoning(
            for: "plain-model", in: [provider]
        )
        #expect(!result)
    }

    @Test("supportsReasoning returns true when reasoning capability is true")
    func supportsReasoningTrue() {
        let model = makeModel(id: "smart-model", reasoning: true)
        let provider = makeProvider(models: ["smart-model": model])
        let result = ProviderSettingsLogic.supportsReasoning(
            for: "smart-model", in: [provider]
        )
        #expect(result)
    }

    @Test("supportsReasoning returns false when reasoning capability is false explicitly")
    func supportsReasoningFalseExplicit() {
        let model = makeModel(id: "no-reason-model", reasoning: false)
        let provider = makeProvider(models: ["no-reason-model": model])
        let result = ProviderSettingsLogic.supportsReasoning(
            for: "no-reason-model", in: [provider]
        )
        #expect(!result)
    }

    @Test("supportsToolcall returns true when capabilities is nil (default)")
    func supportsToolcallDefaultTrue() {
        let model = makeModel(id: "default-model")
        let provider = makeProvider(models: ["default-model": model])
        let result = ProviderSettingsLogic.supportsToolcall(
            for: "default-model", providerID: nil, in: [provider], customProviders: []
        )
        #expect(result)
    }

    @Test("supportsToolcall returns false when explicitly set to false")
    func supportsToolcallExplicitFalse() {
        let model = makeModel(id: "no-tool-model", toolcall: false)
        let provider = makeProvider(models: ["no-tool-model": model])
        let result = ProviderSettingsLogic.supportsToolcall(
            for: "no-tool-model", providerID: nil, in: [provider], customProviders: []
        )
        #expect(!result)
    }

    @Test("supportsPlanAgent returns true when capabilities is nil (default)")
    func supportsPlanDefaultTrue() {
        let model = makeModel(id: "default-model")
        let provider = makeProvider(models: ["default-model": model])
        let result = ProviderSettingsLogic.supportsPlanAgent(
            for: "default-model", providerID: nil, in: [provider], customProviders: []
        )
        #expect(result)
    }

    @Test("supportsPlanAgent returns false only when plan is explicitly false AND reasoning is nil AND toolcall is nil")
    func supportsPlanExplicitFalse() {
        // When plan is explicitly false, but other caps are nil → plan is false
        let model = makeModel(id: "no-plan-model", toolcall: true, plan: false)
        let provider = makeProvider(models: ["no-plan-model": model])
        let result = ProviderSettingsLogic.supportsPlanAgent(
            for: "no-plan-model", providerID: nil, in: [provider], customProviders: []
        )
        #expect(!result)
    }

    @Test("supportsPlanAgent returns true when plan is explicitly true")
    func supportsPlanExplicitTrue() {
        let model = makeModel(id: "plan-model", plan: true)
        let provider = makeProvider(models: ["plan-model": model])
        let result = ProviderSettingsLogic.supportsPlanAgent(
            for: "plan-model", providerID: nil, in: [provider], customProviders: []
        )
        #expect(result)
    }

    // MARK: - 2. Variant tests

    @Test("availableVariants empty when model doesn't support reasoning")
    func variantsEmptyWhenNoReasoning() {
        let model = makeModel(
            id: "no-reason-model",
            reasoning: false,
            variants: ["high": MimoModelVariant(reasoningEffort: "high")]
        )
        let provider = makeProvider(models: ["no-reason-model": model])
        let variants = ProviderSettingsLogic.availableVariants(
            for: "no-reason-model", in: [provider]
        )
        #expect(variants.isEmpty)
    }

    @Test("availableVariants returns sorted keys when reasoning supported")
    func variantsReturnedWhenReasoningSupported() {
        let model = makeModel(
            id: "reason-model",
            reasoning: true,
            variants: [
                "high": MimoModelVariant(reasoningEffort: "high"),
                "low": MimoModelVariant(reasoningEffort: "low"),
                "medium": MimoModelVariant(reasoningEffort: "medium")
            ]
        )
        let provider = makeProvider(models: ["reason-model": model])
        let variants = ProviderSettingsLogic.availableVariants(
            for: "reason-model", in: [provider]
        )
        #expect(variants == ["high", "low", "medium"])
    }

    @Test("availableVariants empty when model has nil variants")
    func variantsEmptyWhenNilVariants() {
        let model = makeModel(id: "no-variant-model", reasoning: true, variants: nil)
        let provider = makeProvider(models: ["no-variant-model": model])
        let variants = ProviderSettingsLogic.availableVariants(
            for: "no-variant-model", in: [provider]
        )
        #expect(variants.isEmpty)
    }

    @Test("normalizedVariant falls back to default when requested variant missing")
    func normalizedVariantFallback() {
        let model = makeModel(
            id: "reason-model",
            reasoning: true,
            variants: [
                "high": MimoModelVariant(reasoningEffort: "high"),
                "medium": MimoModelVariant(reasoningEffort: "medium")
            ]
        )
        let provider = makeProvider(models: ["reason-model": model])
        let result = ProviderSettingsLogic.normalizedVariant(
            "low", for: "reason-model", in: [provider]
        )
        #expect(result == "high") // Falls back to default (first available = "high")
    }

    @Test("normalizedVariant returns nil when no variants available")
    func normalizedVariantNilWhenNoVariants() {
        let model = makeModel(id: "plain-model", reasoning: false)
        let provider = makeProvider(models: ["plain-model": model])
        let result = ProviderSettingsLogic.normalizedVariant(
            "high", for: "plain-model", in: [provider]
        )
        #expect(result == nil)
    }

    @Test("defaultVariant prefers high when available")
    func defaultVariantPrefersHigh() {
        let model = makeModel(
            id: "reason-model",
            reasoning: true,
            variants: [
                "high": MimoModelVariant(reasoningEffort: "high"),
                "medium": MimoModelVariant(reasoningEffort: "medium"),
                "low": MimoModelVariant(reasoningEffort: "low")
            ]
        )
        let provider = makeProvider(models: ["reason-model": model])
        let result = ProviderSettingsLogic.defaultVariant(for: "reason-model", in: [provider])
        #expect(result == "high")
    }

    @Test("defaultVariant picks last variant when high not available")
    func defaultVariantFallback() {
        let model = makeModel(
            id: "reason-model",
            reasoning: true,
            variants: [
                "low": MimoModelVariant(reasoningEffort: "low"),
                "medium": MimoModelVariant(reasoningEffort: "medium")
            ]
        )
        let provider = makeProvider(models: ["reason-model": model])
        let result = ProviderSettingsLogic.defaultVariant(for: "reason-model", in: [provider])
        #expect(result == "medium") // Last sorted
    }

    // MARK: - 3. Provider Selection Edge Cases

    @Test("resolveProviderID returns nil for empty modelID")
    func resolveProviderIDEmptyModel() {
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "", selectedProviderID: "test",
            in: [], customProviders: []
        )
        #expect(result == nil)
    }

    @Test("resolveProviderID finds model across providers")
    func resolveProviderIDCrossProvider() {
        let model = makeModel(id: "shared-model")
        let provider1 = makeProvider(id: "p1", models: ["other-model": makeModel(id: "other-model")])
        let provider2 = makeProvider(id: "p2", models: ["shared-model": model])
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "shared-model", selectedProviderID: "",
            in: [provider1, provider2], customProviders: []
        )
        #expect(result == "p2")
    }

    @Test("resolveProviderID respects selectedProviderID when model exists there")
    func resolveProviderIDRespectsSelection() {
        let model = makeModel(id: "shared-model")
        let provider1 = makeProvider(id: "p1", models: ["shared-model": model])
        let provider2 = makeProvider(id: "p2", models: ["shared-model": model])
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "shared-model", selectedProviderID: "p2",
            in: [provider1, provider2], customProviders: []
        )
        #expect(result == "p2") // Keeps p2 even though p1 also has it
    }

    @Test("resolveProviderID returns nil when model not found")
    func resolveProviderIDModelNotFound() {
        let result = ProviderSettingsLogic.resolveProviderID(
            for: "nonexistent-model", selectedProviderID: "",
            in: [], customProviders: []
        )
        #expect(result == nil)
    }

    @Test("mergeModelIDs deduplicates across providers")
    func mergeModelIDsDedup() {
        let modelA = makeModel(id: "model-a")
        let modelB = makeModel(id: "model-b")
        let provider1 = makeProvider(id: "p1", models: ["model-a": modelA, "model-b": modelB])
        let provider2 = makeProvider(id: "p2", models: ["model-a": modelA])
        let result = ProviderSettingsLogic.mergeModelIDs(
            serverProviders: [provider1, provider2],
            customProviders: []
        )
        #expect(result == ["model-a", "model-b"])
    }

    // MARK: - 4. Custom Provider Edge Cases

    @Test("isCustomProvider returns true for matching custom provider")
    func isCustomProviderTrue() {
        let custom = CustomProvider(id: "custom-1", name: "Custom", type: .openAI, baseURL: "https://api.example.com", apiKey: "", isEnabled: true, models: ["gpt-4"], supportsTools: true, acpEnabled: false)
        let result = ProviderSettingsLogic.isCustomProvider("custom-1", customProviders: [custom])
        #expect(result)
    }

    @Test("supportsToolcall for custom provider uses its supportsTools flag")
    func supportsToolcallCustomProvider() {
        let custom = CustomProvider(id: "custom-1", name: "Custom", type: .openAI, baseURL: "https://api.example.com", apiKey: "", isEnabled: true, models: ["gpt-4"], supportsTools: false, acpEnabled: false)
        let result = ProviderSettingsLogic.supportsToolcall(
            for: "gpt-4", providerID: "custom-1",
            in: [], customProviders: [custom]
        )
        #expect(!result)
    }

    @Test("supportsReasoning for custom provider returns false")
    func supportsReasoningCustomProvider() {
        let custom = CustomProvider(id: "custom-1", name: "Custom", type: .openAI, baseURL: "https://api.example.com", apiKey: "", isEnabled: true, models: ["gpt-4"], supportsTools: true, acpEnabled: false)
        let result = ProviderSettingsLogic.supportsReasoning(
            for: "gpt-4", in: [], providerID: "custom-1", customProviders: [custom]
        )
        #expect(!result)
    }

    // MARK: - 5. CapabilityGates Integration
}
