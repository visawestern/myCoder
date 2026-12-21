import Foundation
import Observation
import Synchronization
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие `AppState+Connectivity`: computeSelectedProviderConnected —
/// remembered-состояние, серверные провайдеры (+ отключённые через
/// ProviderEnablementStore), кастомные (enabled + требования API-ключа),
/// локальные, непройденный отбор → false; selectedProviderConnected — кэш с
/// TTL для неизменившегося результата проверки,
/// и ручная инвалидация при изменениях конфигурации.
@MainActor
@Suite("AppState — связь выбранного провайдера", .serialized)
struct AppStateConnectivityTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("conn"))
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

    @Test("Тёплый статус наблюдает живое подключение серверного провайдера")
    func serverReadinessUpdatesWarmLookup() {
        let state = makeState()
        state.selectedProviderID = "server-ready"
        state.serverProviders = [MimoProviderResponse(id: "server-ready", name: "S", models: [:])]
        state.providerConnectivity = ["server-ready": true]
        #expect(!state.selectedProviderConnected)

        let changes = Mutex(0)
        let warm = withObservationTracking {
            state.selectedProviderConnected
        } onChange: {
            changes.withLock { $0 += 1 }
        }
        #expect(!warm)

        state.serverConnected = true
        #expect(changes.withLock { $0 } == 1)
        #expect(state.selectedProviderConnected)
        state.serverConnected = false
        #expect(!state.selectedProviderConnected)

        // Catalog membership is a live input too: the same ID now falls back
        // to its remembered status rather than keeping the stale server result.
        state.serverProviders = []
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

    @Test("Новый результат проверки сразу заменяет старый, даже при тёплом кэше")
    func freshProbeResultIsVisibleImmediately() {
        let state = makeState()
        state.selectedProviderID = "mimo"
        state.serverProviders = []
        state.customProviders = []
        state.providerConnectivity = ["mimo": false]
        #expect(state.selectedProviderConnected == false)
        state.providerConnectivity = ["mimo": true]
        #expect(state.selectedProviderConnected == true)
        // Warm true independently so the opposite transition also tests cache reuse.
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == true)
        state.providerConnectivity = ["mimo": false]
        #expect(state.selectedProviderConnected == false)
    }

    @Test("Архивный веб-провайдер: даже с сохранённым логином не подключён")
    func webProvider() {
        let state = makeState()
        let connected = WebProviderConfig(id: "w-on", vendor: .kimi,
                                          loginConfirmedAt: Date())
        let offline = WebProviderConfig(id: "w-off", vendor: .kimi,
                                        loginConfirmedAt: nil)
        WebProviderStore.save([connected, offline], defaults: state.defaults)

        state.selectedProviderID = "web:w-on"
        #expect(!state.selectedProviderConnected, "Archived browser login is not an available model transport")

        state.selectedProviderID = "web:w-off"
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == false, "логин не подтверждён")
    }

    @Test("локальный провайдер: enabled → подключён; выключенный — нет")
    func localProvider() {
        let state = makeState()
        LocalProviderLogic.save([
            LocalProviderConfig(id: "loc-on", kind: .strata, isEnabled: true),
            LocalProviderConfig(id: "loc-off", kind: .strata, isEnabled: false)
        ], defaults: state.defaults)

        state.selectedProviderID = "loc-on"
        #expect(state.selectedProviderConnected)

        state.selectedProviderID = "loc-off"
        state.invalidateProviderConnectedCache()
        #expect(state.selectedProviderConnected == false)
    }
}
