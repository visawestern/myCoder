import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие возможностей моделей: reasoning/toolcall/plan-агент, уровни
/// мышления и их нормализация, варианты и провайдер опций.
///
/// Входы: `MimoProviderResponse` с моделями разной способности (reasoning,
/// plan, toolcall). Выходи: проверенные флаги и нормализованные уровни.
@Suite("ProviderSettingsLogic — дополнительные возможности")
struct ProviderCapabilitiesExtraTests {

    private func providers(
        _ models: [String: MimoProviderModel],
        providerID: String = "p1"
    ) -> [MimoProviderResponse] {
        [MimoProviderResponse(id: providerID, name: "Serve", models: models)]
    }

    private func model(_ id: String,
                       reasoning: Bool? = nil,
                       toolcall: Bool? = nil,
                       plan: Bool? = nil,
                       vision: Bool? = nil) -> MimoProviderModel {
        MimoProviderModel(id: id, capabilities: MimoModelCapabilities(
            reasoning: reasoning, toolcall: toolcall, plan: plan, vision: vision))
    }

    // MARK: - reasoning / thinking

    @Test("supportsReasoning: с и без способности")
    func supportsReasoning() {
        let capable = providers(["m1": model("m1", reasoning: true)])
        #expect(ProviderSettingsLogic.supportsReasoning(for: "m1", in: capable))
        let incapable = providers(["m1": model("m1", reasoning: false)])
        #expect(!ProviderSettingsLogic.supportsReasoning(for: "m1", in: incapable))
        let unknown = providers(["m1": model("m1")])
        #expect(!ProviderSettingsLogic.supportsReasoning(for: "m1", in: unknown))
        // Кастомный провайдер — reasoning не считаем.
        #expect(!ProviderSettingsLogic.supportsReasoning(
            for: "m1", in: unknown, providerID: "c1",
            customProviders: [CustomProvider(id: "c1", name: "C", type: .openAI,
                                             baseURL: "http://x")]))
    }

    // MARK: - toolcall / plan

    @Test("supportsToolcall: кастом, явный флаг и по умолчанию")
    func supportsToolcall() {
        let custom = CustomProvider(id: "c1", name: "C", type: .openAI,
                                    baseURL: "http://x", supportsTools: false)
        #expect(!ProviderSettingsLogic.supportsToolcall(
            for: "m1", providerID: "c1", in: [], customProviders: [custom]))

        let capable = providers(["m1": model("m1", toolcall: true)])
        #expect(ProviderSettingsLogic.supportsToolcall(for: "m1", providerID: "p1",
                                                      in: capable,
                                                      customProviders: []))
        let incapable = providers(["m1": model("m1", toolcall: false)])
        #expect(!ProviderSettingsLogic.supportsToolcall(for: "m1", providerID: "p1",
                                                       in: incapable,
                                                       customProviders: []))
        // Нет сведений — по умолчанию инструменты доступны.
        let unknown = providers(["m1": model("m1")])
        #expect(ProviderSettingsLogic.supportsToolcall(for: "m1", providerID: "p1",
                                                       in: unknown,
                                                       customProviders: []))
    }

    @Test("supportsPlanAgent: явный plan, отсутствие и производный флаг")
    func supportsPlanAgent() {
        let planOn = providers(["m1": model("m1", plan: true)])
        #expect(ProviderSettingsLogic.supportsPlanAgent(for: "m1", providerID: "p1",
                                                       in: planOn,
                                                       customProviders: []))
        let planOff = providers(["m1": model("m1", plan: false)])
        #expect(!ProviderSettingsLogic.supportsPlanAgent(for: "m1", providerID: "p1",
                                                        in: planOff,
                                                        customProviders: []))
        // plan не указан: производный ответ от reasoning/toolcall.
        let derived = providers(["m1": model("m1", reasoning: false, toolcall: false)])
        #expect(!ProviderSettingsLogic.supportsPlanAgent(for: "m1", providerID: "p1",
                                                        in: derived,
                                                        customProviders: []))
        // Кастомный провайдер — plan-агент доступен.
        #expect(ProviderSettingsLogic.supportsPlanAgent(
            for: "m1", providerID: "c1", in: [],
            customProviders: [CustomProvider(id: "c1", name: "C", type: .openAI,
                                             baseURL: "http://x")]))
        // Нет сведений о модели — доступно.
        let unknown = providers(["m1": model("m1")])
        #expect(ProviderSettingsLogic.supportsPlanAgent(for: "m1", providerID: "p1",
                                                       in: unknown,
                                                       customProviders: []))
    }

    // MARK: - variants / labels

    @Test("variantLabel")
    func variantLabels() {
        #expect(ProviderSettingsLogic.variantLabel("high") == "High")
    }
}