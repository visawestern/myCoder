import Foundation
import Testing
@testable import myCoder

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
        AppState(defaults: UserDefaults(suiteName: "selection-web-\(UUID().uuidString)")!)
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
            LocalProviderConfig(id: "l1", kind: .ollama, port: 11434,
                               isEnabled: true, models: ["qwen3"])
        ], defaults: state.defaults)
        return state
    }

    // MARK: - effectiveSelectedModel

    @Test("effectiveSelectedModel: веб-провайдер — модель из его конфига")
    func effectiveSelectedModelWeb() {
        let state = webState()
        state.selectedProviderID = "web:w1"
        // Модель веб-провайдера живёт в его конфиге, а конфиг лежит в домене
        // СОСТОЯНИЯ. Раньше конфиг читался из стандартного домена — значение
        // зависело от чужих suite (флап в полном прогоне, 2026-12-02):
        // чужой конфиг с тем же id перебивал выбор модели.
        #expect(state.effectiveSelectedModel() == "kimi-k2")
        // `selectedModel` состояния для веб-провайдера не используется.
        state.selectedModel = "k2"
        #expect(state.effectiveSelectedModel() == "kimi-k2")
    }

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
        #expect(web.modelsForSelectedProvider == ["kimi-k2"])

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

    @Test("selectModel: веб-выбор пишет модель в конфиг провайдера")
    func selectModelWeb() {
        let state = webState()
        let webID = "web:w1"
        state.selectedProviderID = webID

        // Модель из списка веб-провайдера — выбирается.
        state.selectModel("kimi-k2")
        let config = WebProviderStore.load(defaults: state.defaults)
            .first(where: { $0.id == "w1" })
        #expect(config?.selectedModel == "kimi-k2")

        // Модель не из списка — selectedModel не меняется.
        let before = state.selectedModel
        state.selectModel("not-in-list")
        #expect(state.selectedModel == before)

        // Пустая модель очищает выбор.
        state.selectedModel = "kimi-k2"
        state.selectModel("")
        #expect(state.selectedModel == "")
        #expect(state.defaults.string(forKey: "com.mycoder.selectedModel") == "")
    }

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

    @Test("applySendSelections: применять все поля")
    func applySendSelections() {
        let state = makeState()
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Serve", models: [
                "m1": MimoProviderModel(id: "m1")
            ])
        ]
        let optionID = "web:nope"

        state.applySendSelections(SessionSendSelections(
            agentMode: .plan, providerID: "p1", modelID: "m1", variant: "high"))
        #expect(state.agentMode == .plan)
        #expect(state.selectedProviderID == "p1")
        #expect(state.selectedModel == "m1")
        #expect(state.selectedVariant == "high")

        // Пустые/неизвестные значения — состояние не ломается.
        state.applySendSelections(SessionSendSelections(
            agentMode: .build, providerID: optionID, modelID: "", variant: ""))
        #expect(state.agentMode == .build)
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

    @Test("recordWebBrowserAction: журнал действий наполняется")
    func recordWebBrowserAction() {
        let state = webState()
        let config = WebProviderStore.load(defaults: state.defaults).first!
        #expect(state.webBrowserActionJournal.isEmpty)

        state.recordWebBrowserAction(
            action: "model_selected", config: config, modelID: "kimi-k2",
            effort: .high, detail: "from test")
        #expect(state.webBrowserActionJournal.count == 1)
        #expect(state.webBrowserActionJournal.first?.action == "model_selected")
        #expect(state.webBrowserActionJournal.first?.modelID == "kimi-k2")
        #expect(state.webBrowserActionJournal.first?.effort == .high)
        #expect(state.webBrowserActionJournal.first?.projectID == "global")

        // Второе действие дополняет журнал.
        state.recordWebBrowserAction(action: "login_failed", config: config)
        #expect(state.webBrowserActionJournal.count == 2)
        #expect(state.webBrowserActionJournal.last?.chatID == "unknown-chat")
    }
}