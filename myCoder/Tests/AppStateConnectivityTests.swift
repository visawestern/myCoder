import Foundation
import Testing
@testable import myCoder

/// Покрытие `AppState+Connectivity`: computeSelectedProviderConnected —
/// remembered-состояние, серверные провайдеры (+ отключённые через
/// ProviderEnablementStore), кастомные (enabled + требования API-ключа),
/// локальные, непройденный отбор → false; selectedProviderConnected — кэш с
/// TTL (повторный вызов отдаёт закэшированное даже при изменившемся стостоянии)
/// и invalidateProviderConnectedCache.
@MainActor
@Suite("AppState — связь выбранного провайдера", .serialized)
struct AppStateConnectivityTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "conn-\(UUID().uuidString)")!)
    }

    @Test("remembered: запомненное состояние решает")
    func remembered() {
        let state = makeState()
        state.selectedProviderID = "mimo"
        state.serverProviders = []
        state.customProviders = []
        state.serverConnected = false
        state.providerConnectivity = ["mimo": true]
        #expect(state.selectedProviderConnected)

        state.providerConnectivity = ["mimo": false]
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == false)
    }

    @Test("серверный провайдер: connected + не отключён → true")
    func serverProvider() {
        let state = makeState()
        state.selectedProviderID = "srv-1"
        state.serverProviders = [MimoProviderResponse(id: "srv-1", name: "S", models: [:])]
        state.serverConnected = true
        #expect(state.selectedProviderConnected)
    }

    @Test("серверный провайдер: отключён гашением — false")
    func serverProviderDisabled() {
        let state = makeState()
        state.selectedProviderID = "srv-2"
        state.serverProviders = [MimoProviderResponse(id: "srv-2", name: "S", models: [:])]
        state.serverConnected = true
        ProviderEnablementStore.setDisabled(true, providerID: "srv-2", defaults: state.defaults)
        defer { ProviderEnablementStore.setDisabled(false, providerID: "srv-2", defaults: state.defaults) }
        #expect(state.selectedProviderConnected == false,
                "погашенный серверный провайдер не считается подключённым")
    }

    @Test("кастомный провайдер: enabled + ключ → true; без ключа → false")
    func customProvider() {
        let state = makeState()
        state.selectedProviderID = "cus-1"
        state.customProviders = [
            CustomProvider(id: "cus-1", name: "C", type: .openAI,
                           baseURL: "https://x/v1", apiKey: "key-1", models: ["m"])
        ]
        #expect(state.selectedProviderConnected, "enabled + непустой ключ")

        state.selectedProviderID = "cus-2"
        state.customProviders = [
            CustomProvider(id: "cus-2", name: "C2", type: .openAI,
                           baseURL: "https://x/v1", apiKey: "", models: ["m"],
                           requiresAPIKey: true)
        ]
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == false,
                "requiresAPIKey + пустой ключ → не готов")
    }

    @Test("несовпадение: неизвестный id → false")
    func unknown() {
        let state = makeState()
        state.selectedProviderID = "nowhere"
        state.serverProviders = [MimoProviderResponse(id: "other", name: "S", models: [:])]
        state.customProviders = []
        state.providerConnectivity = [:]
        #expect(state.selectedProviderConnected == false)
    }

    @Test("кэш: TTL-окно отдаёт старое значение, invalidate — пересчитывает")
    func cacheTTL() {
        let state = makeState()
        state.selectedProviderID = "mimo"
        state.serverProviders = []
        state.customProviders = []
        state.providerConnectivity = ["mimo": false]
        // Первый вызов: false + запись в кэш.
        #expect(state.selectedProviderConnected == false)
        // Меняем remembered ПОД кэшем — кэш ещё жив (TTL 5с).
        state.providerConnectivity = ["mimo": true]
        #expect(state.selectedProviderConnected == false, "кэш отдаёт старое")
        // Инвалидация → пересчёт.
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == true, "после invalidate — новое")
    }

    @Test("web-провайдер: подтверждённый логин → подключён; без — нет")
    func webProvider() {
        let state = makeState()
        let connected = WebProviderConfig(id: "w-on", vendor: .kimi,
                                          loginConfirmedAt: Date())
        let offline = WebProviderConfig(id: "w-off", vendor: .kimi,
                                        loginConfirmedAt: nil)
        WebProviderStore.save([connected, offline], defaults: state.defaults)

        state.selectedProviderID = "web:w-on"
        #expect(state.selectedProviderConnected, "web: + loginConfirmedAt → connected")

        state.selectedProviderID = "web:w-off"
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == false, "логин не подтверждён")
    }

    @Test("локальный провайдер: enabled → подключён; выключенный — нет")
    func localProvider() {
        let state = makeState()
        // computeSelectedProviderConnected читает LocalProviderLogic.load()
        // БЕЗ defaults — то есть UserDefaults.standard. Сеем standard с
        // cleanup (паттерн SendRoutingTests с UserDefaults).
        LocalProviderLogic.save([
            LocalProviderConfig(id: "loc-on", kind: .ollama, isEnabled: true),
            LocalProviderConfig(id: "loc-off", kind: .strata, isEnabled: false)
        ], defaults: .standard)
        defer { UserDefaults.standard.removeObject(forKey: LocalProviderLogic.storageKey) }

        state.selectedProviderID = "loc-on"
        #expect(state.selectedProviderConnected)

        state.selectedProviderID = "loc-off"
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == false)
    }
}