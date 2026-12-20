import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие веток выбора модели для веб- и локальных провайдеров,
/// применении выбора при отправке и журнала действий веб-браузера.
///
/// Входы: `AppState` в изолированном доме UserDefaults; веб- и локальные
/// провайдеры поселяются в этом же доме (сеть не используется).
/// Выходы: проверенные эффективная модель, списки моделей и применённые
/// при отправке выборы.
@MainActor
@Suite("AppState — выбор модели веб/локальных провайдеров", .serialized)
struct AppStateModelSelectionWebTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("selection-web"))
    }

    private func webState() -> AppState {
        let state = makeState()
        var config = WebProviderConfig(id: "w1", vendor: .kimi,
                                      loginConfirmedAt: Date())
        config.selectedModel = "k2"
        config.manuallyAddedModels = ["kimi-k2"]
        WebProviderStore.save([config], defaults: state.defaults)
        return state
    }

    private func localState() -> AppState {
        let state = makeState()
        LocalProviderLogic.save([
            LocalProviderConfig(id: "l1", kind: .strata, port: 8399,
                               isEnabled: true, models: ["qwen3"])
        ], defaults: state.defaults)
        return state
    }

    @Test("Opening old settings does not republish the provider or rewrite its blob")
    func retiredWebSelectionIsReadOnly() throws {
        let state = webState()
        let original = try #require(state.defaults.data(forKey: WebProviderStore.storageKey))
        var records = try #require(JSONSerialization.jsonObject(with: original) as? [[String: Any]])
        records[0]["futureMetadata"] = "must survive readback"
        let archived = try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
        state.defaults.set(archived, forKey: WebProviderStore.storageKey)
        state.selectedProviderID = "web:w1"
        state.selectedModel = "archived-label"
        state.validateAndReconcileSelections()
        #expect(state.selectedProviderID == "web:w1")
        #expect(state.selectedModel == "archived-label")
        #expect(!state.providerOptions.contains { $0.id == "web:w1" })
        #expect(state.modelsForSelectedProvider.isEmpty)
        #expect(!WebProviderStore.load(defaults: state.defaults).isEmpty)
        #expect(state.defaults.data(forKey: WebProviderStore.storageKey) == archived)
    }

    // MARK: - effectiveSelectedModel


    @Test("effectiveSelectedModel: без веб-провайдера — selectedModel состояния")
    func effectiveSelectedModelWithoutWebProvider() {
        let state = makeState()
        state.selectedModel = "k2"
        #expect(state.effectiveSelectedModel() == "k2")
    }

    @Test("effectiveSelectedModel: обычный провайдер отдаёт selectedModel")
    func effectiveSelectedModelPlain() {
        let state = makeState()
        state.selectedModel = "gpt-4o"
        #expect(state.effectiveSelectedModel() == "gpt-4o")
    }

    // MARK: - modelsForSelectedProvider

    @Test("modelsForSelectedProvider: веб, локальный, серверный и пустой")
    func modelsForSelectedProvider() {
        let web = webState()
        web.selectedProviderID = "web:w1"
        #expect(web.modelsForSelectedProvider.isEmpty)

        let local = localState()
        local.selectedProviderID = "l1"
        #expect(local.modelsForSelectedProvider == ["qwen3"])

        let plain = makeState()
        #expect(plain.modelsForSelectedProvider.isEmpty)

        let served = makeState()
        served.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "b": MimoProviderModel(id: "b"), "a": MimoProviderModel(id: "a")
            ])
        ]
        served.selectedProviderID = "p1"
        #expect(served.modelsForSelectedProvider == ["a", "b"])
    }

    // MARK: - selectModel


    @Test("selectModel: серверный провайдер — обычное сохранение")
    func selectModelServer() {
        let state = makeState()
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "m1": MimoProviderModel(id: "m1")
            ])
        ]
        state.selectedProviderID = "p1"
        state.selectModel("m1")
        #expect(state.selectedModel == "m1")
        #expect(state.defaults.string(forKey: "com.mycoder.selectedModel") == "m1")
        #expect(state.defaults.string(forKey: "com.mycoder.preferredModelID") == "m1")
    }

    // MARK: - supportsReasoningForSelection

    @Test("supportsReasoningForSelectedModel: не падает без выбора")
    func supportsReasoning() {
        let state = makeState()
        _ = state.supportsReasoningForSelectedModel
        #expect(Bool(true))
    }

    // MARK: - applySendSelections

    @Test("applySendSelections: активный API и отсутствующий в каталоге API")
    func applySendSelections() {
        let state = AppState(defaults: TestDefaults("selection-active-send"),
                             databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "m1": MimoProviderModel(id: "m1")
            ])
        ]
        state.applySendSelections(SessionSendSelections(
            agentMode: .plan, providerID: "p1", modelID: "m1", variant: "high"))
        #expect(state.agentMode == .plan)
        #expect(state.selectedProviderID == "p1")
        #expect(state.selectedModel == "m1")
        #expect(state.selectedVariant == "high")

        // Отсутствующий API не подменяет текущий выбор, но режим задан явно.
        state.applySendSelections(SessionSendSelections(
            agentMode: .build, providerID: "unconfigured-api-fixture", modelID: "", variant: ""))
        #expect(state.agentMode == .build)
        #expect(state.selectedProviderID == "p1")
        #expect(state.selectedModel == "m1")
        #expect(state.selectedVariant == "high")
    }

    @Test("applySendSelections: архивный веб-провайдер не меняет режим и не подменяется действующим")
    func applyArchivedSendSelections() {
        let state = AppState(defaults: TestDefaults("selection-archived-send"),
                             databaseBridge: DatabaseBridge(db: .createInMemory()))
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Fixture API", models: [
                "m1": MimoProviderModel(id: "m1")
            ])
        ]
        state.agentMode = .plan
        state.selectedProviderID = "p1"
        state.selectedModel = "m1"
        state.selectedVariant = "high"
        let archivedID = "web:nope"

        state.applySendSelections(SessionSendSelections(
            agentMode: .build, providerID: archivedID, modelID: "archived-model", variant: "archived-variant"))

        #expect(state.agentMode == .plan)
        #expect(state.selectedProviderID == archivedID)
        #expect(state.selectedModel == "archived-model")
        #expect(state.selectedVariant.isEmpty)
        #expect(state.providerOptions.contains { $0.id == "p1" })
        #expect(!state.providerOptions.contains { $0.id == archivedID })
        #expect(state.modelsForSelectedProvider.isEmpty)
        #expect(!state.selectedProviderConnected)
    }

    @Test("applySendSelections: модель вне списка веб-провайдера и plan-gate fallback")
    func applySendSelectionsUnknownModel() {
        let state = makeState()
        state.serverProviders = [
            MimoProviderResponse(id: "p2", name: "Serve2", models: [
                "m2": MimoProviderModel(id: "m2", capabilities: MimoModelCapabilities(
                    reasoning: false, toolcall: false, plan: false
                ))
            ])
        ]
        state.applySendSelections(SessionSendSelections(
            agentMode: .plan, providerID: "p2", modelID: "m2", variant: ""))
        #expect(state.selectedModel == "m2")
        // Модель без plan-возможности честно откатывает режим в build.
        #expect(state.agentMode == .build)
    }

    // MARK: - recordWebBrowserAction

}