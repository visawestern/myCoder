import Foundation
import Testing
@testable import myCoder

/// Покрытие обновления усилий веб-провайдера: чистые функции применения
/// уровней и сводки, шов `refreshWebEffort(using:effortSelector:for:)` с
/// подменённым мостом (успех, отказ навигации, отсутствие ввода, отсутствие
/// уровней) и ветки `refreshWebEffort`/`refreshWebModelsAndEffort` без движка.
///
/// Входы: `AppState` в изолированном доме UserDefaults, скриптованный мост.
/// Выходы: сообщения обновления, сохранённый конфиг, сводка по моделям.
/// Зависимости: только Foundation; реальный браузер и движок не запускаются.
@MainActor
@Suite("AppState — обновление усилий веб-провайдера", .serialized)
struct AppStateWebProvidersRefreshTests {

    // MARK: - скриптованный мост

    /// Минимальный мост для `WebModelDiscovery.discoverEffort`: режимы
    /// задают наличие ввода/селектора усилий и отказ навигации.
    private final class ScriptedBridge: BrowserAutomationBridge, @unchecked Sendable {
        enum Mode: Equatable {
            case success
            case noInput
            case noEffort
            case navigateFails
            case existsThrows
        }

        private let mode: Mode

        init(mode: Mode) {
            self.mode = mode
        }

        func navigate(to url: String) async throws {
            if mode == .navigateFails {
                throw NSError(domain: "test", code: 42,
                              userInfo: [NSLocalizedDescriptionKey: "nav boom"])
            }
        }

        func typeText(_ text: String, into selector: String,
                      humanized: Bool, pressEnter: Bool) async throws {}

        func click(selector: String) async throws {}

        func readText(selector: String) async throws -> String {
            selector == ".effort-item" ? "Low" : "Low\nHigh"
        }

        func exists(selector: String) async throws -> Bool {
            if mode == .existsThrows {
                throw NSError(domain: "test", code: 8,
                              userInfo: [NSLocalizedDescriptionKey: "exists boom"])
            }
            if mode == .noInput { return false }
            if selector.contains("textarea") { return true }
            if mode == .noEffort { return false }
            return true
        }

        func pageText() async throws -> String { "" }
        func currentURL() async throws -> String { "" }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func screenshot(selector: String?) async throws -> Data { Data() }
        func wait(ms: Int) async {}
        func evaluateJS(_ script: String) async throws -> Any? { ["Low", "High"] }
    }

    // MARK: - фикстуры

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "web-refresh-\(UUID().uuidString)")!)
    }

    private func webConfig(id: String = "w1",
                           vendor: WebChatVendor = .kimi,
                           models: [WebProviderModel] = [
                               WebProviderModel(name: "k2", availableEfforts: [],
                                                isLiveDiscovered: true)
                           ],
                           customModelSelector: String? = nil) -> WebProviderConfig {
        var config = WebProviderConfig(id: id, vendor: vendor,
                                       customModelSelector: customModelSelector)
        config.discoveredModels = models
        config.selectedModel = models.first?.name ?? ""
        return config
    }

    private func seed(_ state: AppState, _ configs: [WebProviderConfig]) {
        WebProviderStore.save(configs, defaults: state.defaults)
    }

    // MARK: - чистые функции

    @Test("webConfigApplyingEfforts: пусто → medium, иначе первый уровень")
    func applyingEfforts() {
        let config = webConfig()

        let empty = AppState.webConfigApplyingEfforts([], to: config)
        #expect(empty.effort == .medium)
        #expect(empty.discoveredEffortLevels.isEmpty)

        let applied = AppState.webConfigApplyingEfforts([.high, .low], to: config)
        #expect(applied.effort == .high)
        #expect(applied.discoveredEffortLevels == [.high, .low])
    }

    @Test("webEffortRefreshSummary: ноль и ненулевое число профилированных моделей")
    func effortSummary() {
        let noEffort = webConfig(models: [
            WebProviderModel(name: "k2", availableEfforts: [], isLiveDiscovered: true)
        ])
        #expect(AppState.webEffortRefreshSummary(for: noEffort)
                == "No per-model effort controls were confirmed.")

        let profiled = webConfig(models: [
            WebProviderModel(name: "k2", availableEfforts: [.low], isLiveDiscovered: true),
            WebProviderModel(name: "k3", availableEfforts: [], isLiveDiscovered: true)
        ])
        #expect(AppState.webEffortRefreshSummary(for: profiled)
                == "Per-model effort detected for 1 model(s).")
    }

    // MARK: - шов refreshWebEffort(using:)

    @Test("refreshWebEffort(using:): успех сохраняет первый уровень")
    func refreshEffortSuccess() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        let message = await state.refreshWebEffort(
            using: ScriptedBridge(mode: .success),
            effortSelector: ".effort-item",
            for: config)

        let expected = String(format: L.t(AppLocalizationKey.locWebLoadedEffort),
                              2, "s", config.displayName)
        #expect(message == expected)

        let stored = WebProviderStore.load(defaults: state.defaults).first
        #expect(stored?.effort == .low)
    }

    @Test("refreshWebEffort(using:): выбранный провайдер переизбирается")
    func refreshEffortReselectsSelectedProvider() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])
        state.selectedProviderID = "web:\(config.id)"

        _ = await state.refreshWebEffort(
            using: ScriptedBridge(mode: .success),
            effortSelector: ".effort-item",
            for: config)

        #expect(state.selectedModel == "k2")
    }

    @Test("refreshWebEffort(using:): отказ навигации → сообщение об ошибке")
    func refreshEffortNavigationFailure() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        let message = await state.refreshWebEffort(
            using: ScriptedBridge(mode: .navigateFails),
            effortSelector: ".effort-item",
            for: config)

        let expected = String(format: L.t(AppLocalizationKey.locWebEffortRefreshFailed),
                              "nav boom")
        #expect(message == expected)
    }

    @Test("refreshWebEffort(using:): нет поля ввода → понятное сообщение")
    func refreshEffortNoInput() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        let message = await state.refreshWebEffort(
            using: ScriptedBridge(mode: .noInput),
            effortSelector: ".effort-item",
            for: config)

        #expect(message == L.t(AppLocalizationKey.locWebInputNotFound))
    }

    @Test("refreshWebEffort(using:): нет уровней → сообщение с именем провайдера")
    func refreshEffortNoLevels() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        let message = await state.refreshWebEffort(
            using: ScriptedBridge(mode: .noEffort),
            effortSelector: ".effort-item",
            for: config)

        let expected = String(format: L.t(AppLocalizationKey.locWebEffortReadFailed),
                              config.displayName)
        #expect(message == expected)
    }

    @Test("refreshWebEffort(using:): exists бросает → сообщение об ошибке")
    func refreshEffortExistsFailure() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        let message = await state.refreshWebEffort(
            using: ScriptedBridge(mode: .existsThrows),
            effortSelector: ".effort-item",
            for: config)

        #expect(message.contains("exists boom"))
    }

    @Test("WebEffortRefreshEnvironment.live: боевые замыкания безопасны без движка")
    func liveEnvironment() {
        let bridge = WebEffortRefreshEnvironment.live.makeBridge("tab-key")
        #expect(bridge is AntiBrowserAutomationBridge)
        // При незапущенном движке замыкание бросает — вызов всё равно
        // покрывает боевой путь `requireEngine`.
        _ = try? WebEffortRefreshEnvironment.live.requireEngine()
    }

    // MARK: - ветки без движка

    @Test("refreshWebEffort: провайдер без селектора усилий → ранний возврат")
    func refreshEffortWithoutSelector() async {
        let state = makeState()
        let config = webConfig(vendor: .custom)
        seed(state, [config])

        let message = await state.refreshWebEffort(for: config)
        #expect(message == L.t(AppLocalizationKey.locWebEffortNoSelector))
    }

    @Test("refreshWebEffort: готовый движок → ключ вкладки и успех")
    func refreshEffortWithReadyEngine() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        var keys: [String] = []
        let environment = WebEffortRefreshEnvironment(
            requireEngine: {},
            makeBridge: { key in
                keys.append(key)
                return ScriptedBridge(mode: .success)
            })

        let message = await state.refreshWebEffort(for: config,
                                                   environment: environment)
        let expected = String(format: L.t(AppLocalizationKey.locWebLoadedEffort),
                              2, "s", config.displayName)
        #expect(message == expected)
        #expect(keys == [AntiBrowserTabManager.makeKey(providerID: config.id,
                                                       projectID: "global",
                                                       chatID: "provider-default")])
    }

    @Test("refreshWebEffort: явные projectID/chatID попадают в ключ вкладки")
    func refreshEffortWithExplicitIDs() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        var keys: [String] = []
        let environment = WebEffortRefreshEnvironment(
            requireEngine: {},
            makeBridge: { key in
                keys.append(key)
                return ScriptedBridge(mode: .success)
            })

        _ = await state.refreshWebEffort(for: config, projectID: "p1",
                                         chatID: "c1",
                                         environment: environment)
        #expect(keys == [AntiBrowserTabManager.makeKey(providerID: config.id,
                                                       projectID: "p1",
                                                       chatID: "c1")])
    }

    @Test("refreshWebEffort: движок не готов → сообщение вместо падения")
    func refreshEffortEngineNotReady() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        let message = await state.refreshWebEffort(for: config)
        #expect(!message.isEmpty)
    }

    @Test("refreshWebEffort: requireEngine бросает → текст ошибки окружения")
    func refreshEffortEnvironmentFailure() async {
        let state = makeState()
        let config = webConfig()
        seed(state, [config])

        let environment = WebEffortRefreshEnvironment(
            requireEngine: {
                throw NSError(domain: "test", code: 7,
                              userInfo: [NSLocalizedDescriptionKey: "engine boom"])
            },
            makeBridge: { _ in ScriptedBridge(mode: .success) })

        let message = await state.refreshWebEffort(for: config,
                                                   environment: environment)
        #expect(message == "engine boom")
    }

    /// Окружение «движка нет»: в полном прогоне чужой suite мог оставить
    /// живый движок на дефолтном порту, и `refreshWebModels` без инъекции уходил
    /// в настоящую браузерную автоматизацию — suite висел навсегда
    /// (проверено: полный прогон 2026-11-17, hang в refreshModelsAndEffort*).
    private func noEngineEnvironment() -> WebEffortRefreshEnvironment {
        WebEffortRefreshEnvironment(
            requireEngine: { throw EngineLocatorError.notFound },
            makeBridge: { _ in
                preconditionFailure("мост не запрашивается: движка нет")
            })
    }

    @Test("refreshWebModelsAndEffort: custom без селектора → быстрый возврат")
    func refreshModelsAndEffortCustom() async {
        let state = makeState()
        let config = webConfig(vendor: .custom)
        seed(state, [config])

        let result = await state.refreshWebModelsAndEffort(for: config,
                                                           environment: noEngineEnvironment())
        #expect(result.modelsMsg == L.t(AppLocalizationKey.locWebNoSelectorYet))
        #expect(result.effortMsg == "No per-model effort controls were confirmed.")
    }

    @Test("refreshWebModelsAndEffort: профилированные модели дают сводку")
    func refreshModelsAndEffortProfiled() async {
        let state = makeState()
        let config = webConfig(vendor: .custom, models: [
            WebProviderModel(name: "k2", availableEfforts: [.high],
                             isLiveDiscovered: true)
        ])
        seed(state, [config])

        let result = await state.refreshWebModelsAndEffort(for: config,
                                                           environment: noEngineEnvironment())
        #expect(result.effortMsg == "Per-model effort detected for 1 model(s).")
    }

    @Test("refreshWebModelsAndEffort: пустое хранилище → сводка из аргумента")
    func refreshModelsAndEffortFallsBackToArgument() async {
        let state = makeState()
        let config = webConfig(vendor: .custom, models: [
            WebProviderModel(name: "k2", availableEfforts: [.high],
                             isLiveDiscovered: true)
        ])

        let result = await state.refreshWebModelsAndEffort(for: config,
                                                           environment: noEngineEnvironment())
        #expect(result.modelsMsg == L.t(AppLocalizationKey.locWebNoSelectorYet))
        #expect(result.effortMsg == "Per-model effort detected for 1 model(s).")
    }
}
