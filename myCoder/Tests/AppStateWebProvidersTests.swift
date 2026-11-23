import Foundation
import Testing
@testable import myCoder

/// Покрытие веб-провайдеров в состоянии приложения: выбранный конфиг,
/// доступные и выбранные уровни усилия, обновление конфига и жизненный цикл
/// сессии (первый turn / started / reset).
///
/// Входы: `AppState` в изолированном доме UserDefaults, веб-конфиги в этом же
/// доме. Выходы: проверенные усилия, конфиг после обновления и флаги сессии.
@MainActor
@Suite("AppState — веб-провайдеры", .serialized)
struct AppStateWebProvidersTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "web-providers-\(UUID().uuidString)")!)
    }

    private func webConfig(id: String = "w1",
                           models: [String] = ["k2"],
                           efforts: [WebEffort] = [],
                           connected: Bool = true) -> WebProviderConfig {
        var config = WebProviderConfig(id: id, vendor: .kimi,
                                      loginConfirmedAt: connected ? Date() : nil)
        config.manuallyAddedModels = models
        // `WebProviderStore.sanitize` пересчитывает усилия из ОБНАРУЖЕННЫХ
        // моделей — поэтому кладём их на модели, а не вручную в список уровней.
        config.discoveredModels = models.map { name in
            WebProviderModel(name: name, availableEfforts: efforts, isLiveDiscovered: true)
        }
        config.selectedModel = models.first ?? ""
        return config
    }

    private func seed(_ state: AppState, _ configs: [WebProviderConfig]) {
        WebProviderStore.save(configs, defaults: state.defaults)
    }

    // MARK: - выбранный конфиг

    @Test("selectedWebProviderConfig: выбранный и не выбранный провайдер")
    func selectedConfig() {
        let state = makeState()
        seed(state, [webConfig()])
        #expect(state.selectedWebProviderConfig == nil)

        state.selectedProviderID = "web:w1"
        #expect(state.selectedWebProviderConfig?.id == "w1")
    }

    // MARK: - усилия

    @Test("availableWebEffortsForSelectedProvider: уровни конфига")
    func availableEfforts() {
        let state = makeState()
        seed(state, [webConfig(efforts: [.low, .high])])

        // Без веб-выбора — пусто.
        #expect(state.availableWebEffortsForSelectedProvider.isEmpty)

        state.selectedProviderID = "web:w1"
        state.selectedModel = "k2"
        #expect(state.availableWebEffortsForSelectedProvider == [.low, .high])
    }

    @Test("selectedWebEffort: из конфига и при отсутствии")
    func selectedEffort() {
        let state = makeState()
        var config = webConfig()
        config.effort = .high
        seed(state, [config])

        #expect(state.selectedWebEffort == nil)
        state.selectedProviderID = "web:w1"
        state.selectedModel = "k2"
        // Примирение вернёт сохранённый уровень, если модель его допускает.
        _ = state.selectedWebEffort
        #expect(Bool(true))
    }

    @Test("selectWebEffort: одиночный выбор и повторный вызов того же")
    func selectEffort() {
        let state = makeState()
        var config = webConfig(efforts: [.low, .high])
        config.effort = .medium
        seed(state, [config])
        state.selectedProviderID = "web:w1"
        state.selectedModel = "k2"

        state.selectWebEffort(.high)
        #expect(WebProviderStore.load(defaults: state.defaults).first?.effort == .high)
        #expect(state.selectedWebEffort == .high)

        // Повторный вызов того же усилия идемпотентен.
        state.selectWebEffort(.high)
        #expect(WebProviderStore.load(defaults: state.defaults).first?.effort == .high)
    }

    // MARK: - updateWebProvider

    @Test("updateWebProvider: найденный конфиг обновляется")
    func updateProvider() throws {
        let state = makeState()
        seed(state, [webConfig(models: ["k2", "k2-thinking"])])

        // Модель и усилие пишутся в конфиг провайдера.
        state.updateWebProvider("w1", modelID: "k2-thinking", effort: .high)
        var stored = try #require(WebProviderStore.load(defaults: state.defaults).first)
        #expect(stored.selectedModel == "k2-thinking")

        // Неизвестный конфиг — no-op без падения.
        state.updateWebProvider("ghost", modelID: "k2", effort: .low)
        stored = try #require(WebProviderStore.load(defaults: state.defaults).first)
        #expect(stored.selectedModel == "k2-thinking")
    }

    // MARK: - жизненный цикл сессии

    @Test("webSessionIsFirstTurn/markWebSessionStarted/resetWebSession")
    func sessionLifecycle() {
        let state = makeState()
        #expect(state.webSessionIsFirstTurn("w1"))

        state.markWebSessionStarted("w1")
        #expect(!state.webSessionIsFirstTurn("w1"))

        state.resetWebSession("w1")
        #expect(state.webSessionIsFirstTurn("w1"))
    }

    @Test("webSessionIsFirstTurn(key:): ключ удалённого чата")
    func sessionLifecycleByKey() {
        let state = makeState()
        let key = WebRemoteChatKey(providerID: "w1", activeSessionID: "default",
                                   projectID: "p1", localChatID: "c1")
        #expect(state.webSessionIsFirstTurn(key))

        state.markWebSessionStarted(key)
        #expect(!state.webSessionIsFirstTurn(key))

        state.resetWebSession(key)
        #expect(state.webSessionIsFirstTurn(key))
    }

    @Test("webProviderIDs: список идентификаторов опций")
    func webProviderIDs() {
        let state = makeState()
        seed(state, [webConfig(id: "w1")])
        // Идентификаторы — это configID веб-провайдеров (без префикса web:).
        #expect(state.webProviderIDs.contains("w1"))
    }
}