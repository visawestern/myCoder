import Foundation
import Testing
@testable import myCoder

/// Ветки `WebModelDiscovery`, не покрытые базовым набором: ChatGPT без
/// model-switcher (pill-fallback), login wall, текстовый фолбэк после пустых
/// DOM-кандидатов, includeAllModels, upgrade-gate и исключение моста.
///
/// Входы: настраиваемый fake `BrowserAutomationBridge` (никакой сети и
/// настоящего браузера), bundled-каталог селекторов.
/// Выходы: проверенные списки моделей и разрушение ошибочных путей.
@MainActor
@Suite("WebModelDiscovery — ветки fallback'ов и защиты")
struct WebModelDiscoveryBranchTests {

    /// Fake-мост: поведение целиком задаётся конфигурацией теста.
    final class ConfigurableBridge: BrowserAutomationBridge {
        var existsSelectors: Set<String> = []
        var dropdownText: String = ""
        var pillText: String = ""
        var pageTextValue: String = ""
        var modelCandidates: [WebModelDOMItem] = []
        var visibleCandidates: [WebModelDOMItem] = []
        var readTextThrows = false
        var clicked: [String] = []

        func navigate(to url: String) async throws {}
        func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
        func click(selector: String) async throws { clicked.append(selector) }
        func readText(selector: String) async throws -> String {
            if readTextThrows { throw BridgeTestError.readFailed }
            if selector.contains("composer-pill") { return pillText }
            return dropdownText
        }
        func exists(selector: String) async throws -> Bool {
            existsSelectors.contains(selector)
        }
        func pageText() async throws -> String { pageTextValue }
        func currentURL() async throws -> String { "https://chatgpt.com/" }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func setLocalStorage(_ values: [String: String]) async throws {}
        func screenshot(selector: String?) async throws -> Data { Data() }
        func stopGeneration() async throws {}
        func wait(ms: Int) async {}
        func waitForSelector(selector: String, timeout: Int) async throws {}
        func readModelItems(modelItemSelector: String) async throws -> [String] { [] }
        func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem] {
            if readTextThrows { throw BridgeTestError.readFailed }
            return modelCandidates
        }
        func clickVisibleTextExact(selector: String, text: String) async throws -> Bool { false }
        func readVisibleModelCandidates() async throws -> [WebModelDOMItem] {
            if readTextThrows { throw BridgeTestError.readFailed }
            return visibleCandidates
        }
        func evaluateJS(_ script: String) async throws -> Any? { nil }
    }

    private enum BridgeTestError: Error { case readFailed }

    private func domItem(_ label: String,
                         fullText: String? = nil,
                         visible: Bool = true,
                         selectable: Bool = true,
                         disabled: Bool = false,
                         leaf: Bool = true) -> WebModelDOMItem {
        WebModelDOMItem(label: label, identity: label, isVisible: visible,
                        isSelectable: selectable, isDisabled: disabled, isLeaf: leaf,
                        sourceSelector: "div.model-item", fullText: fullText)
    }

    // MARK: - ChatGPT

    @Test("ChatGPT без model-switcher: Reasoning-пилюля даёт Auto-модели")
    func chatGPTPillFallback() async {
        let bridge = ConfigurableBridge()
        bridge.existsSelectors = [] // конкретный switcher отсутствует
        bridge.pillText = "Размышление"

        let models = await WebModelDiscovery.discover(
            using: bridge,
            dropdownSelector: "button[data-testid*='model-switcher']",
            vendor: .chatgpt)
        #expect(models?.map(\.name).contains("ChatGPT Auto (Reasoning)") == true)
        #expect(models?.map(\.name).contains("ChatGPT Auto (Instant)") == true)
    }

    @Test("ChatGPT без switcher и пилюли: текстовый фолбэк даёт одну модель")
    func chatGPTTextFallbackSingle() async {
        let bridge = ConfigurableBridge()
        bridge.existsSelectors = ["button.dummy"] // switcher не найден, dropdown — найден
        bridge.dropdownText = "GPT-5\nInstant"

        let models = await WebModelDiscovery.discover(
            using: bridge,
            dropdownSelector: "button.model-menu",
            vendor: .chatgpt)
        // includeAllModels = false → ровно одна модель (2026-UI правило).
        #expect(models?.count == 1)
        #expect(models?.first?.name.contains("GPT") == true)
    }

    @Test("ChatGPT includeAllModels: текст-фолбкуп возвращает все модели")
    func chatGPTTextFallbackAll() async {
        let bridge = ConfigurableBridge()
        bridge.existsSelectors = ["button.model-menu"]
        bridge.dropdownText = "GPT-5\nGPT-4o"

        let models = await WebModelDiscovery.discover(
            using: bridge,
            dropdownSelector: "button.model-menu",
            vendor: .chatgpt,
            includeAllModels: true)
        #expect(models?.count == 2)
    }

    // MARK: - Login wall

    @Test("Kimi: пустые DOM-кандидаты + логин-стена → пустой список")
    func kimiLoginWall() async {
        let bridge = ConfigurableBridge()
        bridge.existsSelectors = ["div.current-model"]
        bridge.modelCandidates = [domItem("Sign in")]
        bridge.pageTextValue = "Войдите в систему, чтобы продолжить"

        let models = await WebModelDiscovery.discover(
            using: bridge,
            dropdownSelector: "div.current-model",
            vendor: .kimi)
        // Логин-стена — это [] (отчёт «нет моделей»), а не stale-данные.
        #expect(models == [])
    }

    // MARK: - Text fallback after empty DOM

    @Test("Kimi: пустые DOM-кандидаты → разбор текста выпадающего списка")
    func kimiTextFallback() async {
        let bridge = ConfigurableBridge()
        bridge.existsSelectors = ["div.current-model"]
        bridge.dropdownText = "Быстрый\nK3\nK3 Swarm"

        let models = await WebModelDiscovery.discover(
            using: bridge,
            dropdownSelector: "div.current-model",
            vendor: .kimi)
        #expect(models?.map(\.name) == ["Быстрый", "K3", "K3 Swarm"])
        #expect(models?.allSatisfy { $0.isLiveDiscovered } == true)
    }

    @Test("Kimi: универсальный fallback-селектор тоже разбирается")
    func kimiFallbackSelectorText() async {
        let bridge = ConfigurableBridge()
        bridge.existsSelectors = ["div.current-model"]
        // Текст только под универсальным селектором, не под dropdown.
        bridge.dropdownText = "K3\nK3 Swarm"

        let models = await WebModelDiscovery.discover(
            using: bridge,
            dropdownSelector: "div.current-model",
            vendor: .kimi)
        #expect(models?.contains { $0.name == "K3" } == true)
    }

    // MARK: - исключение моста

    @Test("Kimi: исключение чтения → мягкий nil вместо stale-данных")
    func kimiBridgeThrow() async {
        let bridge = ConfigurableBridge()
        bridge.existsSelectors = ["div.current-model"]
        bridge.readTextThrows = true

        let models = await WebModelDiscovery.discover(
            using: bridge,
            dropdownSelector: "div.current-model",
            vendor: .kimi)
        // LLM-фолбэк без internalComplete молчит, chatGPTModeFallback только
        // для chatgpt → честный nil.
        #expect(models == nil)
    }

    // MARK: - login wall / omission

    @Test("isLoginWall: маркеры входа и обычный текст")
    func isLoginWallBranches() async {
        for marker in ["Войдите в систему", "Sign up free", "Continue with Google"] {
            let bridge = ConfigurableBridge()
            bridge.pageTextValue = marker
            #expect(await WebModelDiscovery.isLoginWall(using: bridge), "маркер \(marker)")
        }
        let clean = ConfigurableBridge()
        clean.pageTextValue = "Обычный чат без ограничений"
        #expect(!(await WebModelDiscovery.isLoginWall(using: clean)))
    }

    @Test("menuItemIsUpgradeGated: исключение чтения → false")
    func upgradeGateReadThrows() async {
        let bridge = ConfigurableBridge()
        bridge.readTextThrows = true
        let gated = await WebModelDiscovery.menuItemIsUpgradeGated(
            using: bridge,
            modelItemSelector: "div.model-item",
            label: "K3")
        #expect(!gated)
    }

    // MARK: - upgrade gate

    @Test("menuItemIsUpgradeGated: тарифный маркер в полном тексте")
    func upgradeGate() async {
        let bridge = ConfigurableBridge()
        bridge.modelCandidates = [domItem("K3 Pro", fullText: "K3 Pro\nUpgrade to Pro")]

        let gated = await WebModelDiscovery.menuItemIsUpgradeGated(
            using: bridge,
            modelItemSelector: "div.model-item",
            label: "K3 Pro")
        #expect(gated)

        let clean = ConfigurableBridge()
        clean.modelCandidates = [domItem("K3", fullText: "K3\nFast")]
        let notGated = await WebModelDiscovery.menuItemIsUpgradeGated(
            using: clean,
            modelItemSelector: "div.model-item",
            label: "K3")
        #expect(!notGated)

        // Мост без кандидатов → false (не gated), без исключения.
        let empty = ConfigurableBridge()
        let emptyGated = await WebModelDiscovery.menuItemIsUpgradeGated(
            using: empty,
            modelItemSelector: "div.model-item",
            label: "K3")
        #expect(!emptyGated)
    }

    // MARK: - canRefresh

    @Test("canRefresh: вендор с селектором выпадающего списка в каталоге")
    func canRefresh() throws {
        let catalog = try WebProviderCatalog.loadBundled()
        // kimi описан в bundled-каталоге с непустым modelDropdown.
        let kimi = try #require(catalog.selectors(for: "kimi"))
        #expect(!kimi.modelDropdown.isEmpty)
        #expect(WebModelDiscovery.canRefresh(WebProviderConfig(vendor: .kimi)) == true)

        // Vendor custom в каталоге отсутствует → селектора нет → refresh off.
        #expect(catalog.selectors(for: "custom") == nil)
        #expect(WebModelDiscovery.canRefresh(WebProviderConfig(vendor: .custom)) == false)
    }

    // MARK: - discoverAllModels

    // MARK: - discoverModelCapabilities

    @Test("discoverModelCapabilities: пустой вход, gated и непроверенная модель")
    func discoverModelCapabilitiesBranches() async {
        // Пустой список — пустой результат, мост не трогаем.
        let empty = await WebModelDiscovery.discoverModelCapabilities(
            using: ConfigurableBridge(), dropdownSelector: "div.current-model",
            vendor: .kimi, models: [], effortDropdownSelector: nil)
        #expect(empty.isEmpty)

        // Модель за тарифной стеной: остаётся с пустыми возможностями и
        // isSelectable = false (клик увёл бы страницу на /upgrade).
        let gatedBridge = ConfigurableBridge()
        gatedBridge.existsSelectors = ["div.current-model"]
        gatedBridge.modelCandidates = [domItem("K3 Pro", fullText: "K3 Pro\nUpgrade to Pro")]
        let gated = await WebModelDiscovery.discoverModelCapabilities(
            using: gatedBridge, dropdownSelector: "div.current-model",
            vendor: .kimi,
            models: [WebProviderModel(name: "K3 Pro")], effortDropdownSelector: nil)
        #expect(gated.count == 1)
        #expect(gated.first?.isSelectable == false)
        #expect(gated.first?.availableEfforts.isEmpty == true)
        #expect(gated.first?.discoveryMessage?.contains("higher plan") == true)

        // Выбор модели не удался: остаётся selectable с пустыми возможностями.
        let unselectableBridge = ConfigurableBridge()
        unselectableBridge.existsSelectors = ["div.current-model"]
        unselectableBridge.modelCandidates = []
        let unverified = await WebModelDiscovery.discoverModelCapabilities(
            using: unselectableBridge, dropdownSelector: "div.current-model",
            vendor: .kimi,
            models: [WebProviderModel(name: "K3")], effortDropdownSelector: nil)
        #expect(unverified.count == 1)
        #expect(unverified.first?.isSelectable == true)
        #expect(unverified.first?.discoveryMessage?.contains("Could not verify") == true)
    }

    @Test("discoverModelCapabilities: выбранная модель + effort из выпадающего списка")
    func discoverModelCapabilitiesWithEffort() async {
        final class EffortBridge: BrowserAutomationBridge {
            func navigate(to url: String) async throws {}
            func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
            func click(selector: String) async throws {}
            func readText(selector: String) async throws -> String {
                selector.contains("effort") ? "Глубокая проработка\nБыстрый" : ""
            }
            func exists(selector: String) async throws -> Bool { true }
            func pageText() async throws -> String { "" }
            func currentURL() async throws -> String { "https://kimi.moonshot.cn/" }
            func cookies() async throws -> [BrowserCookie] { [] }
            func setCookies(_ cookies: [BrowserCookie]) async throws {}
            func setLocalStorage(_ values: [String: String]) async throws {}
            func screenshot(selector: String?) async throws -> Data { Data() }
            func stopGeneration() async throws {}
            func wait(ms: Int) async {}
            func waitForSelector(selector: String, timeout: Int) async throws {}
            func readModelItems(modelItemSelector: String) async throws -> [String] { [] }
            func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem] {
                [WebModelDOMItem(label: "K3", identity: "K3", isVisible: true, isSelectable: true,
                                 isDisabled: false, isLeaf: true,
                                 sourceSelector: "div.model-item", fullText: nil)]
            }
            func clickVisibleTextExact(selector: String, text: String) async throws -> Bool { true }
            func readVisibleModelCandidates() async throws -> [WebModelDOMItem] {
                [WebModelDOMItem(label: "Deep thinking", identity: "dt", isVisible: true,
                                 isSelectable: true, isDisabled: false, isLeaf: true,
                                 sourceSelector: ".effort-value", fullText: nil)]
            }
            func evaluateJS(_ script: String) async throws -> Any? {
                // readVisibleTexts (JS заканчивается на filter(Boolean)) ждёт
                // массив строк; профиль параметров — JSON-строку.
                if script.contains("numberValue") {
                    // Профиль параметров — JSON-снимок DOM.
                    return #"{"keys":["temperature"],"labels":["Temperature"],"temperature":0.7,"maxTokens":2048,"topP":0.9}"#
                }
                return ["Глубокая проработка", "Быстрый"]
                return #"{"keys":["temperature"],"labels":["Temperature"],"temperature":0.7,"maxTokens":2048,"topP":0.9}"#
            }
        }

        let models = await WebModelDiscovery.discoverModelCapabilities(
            using: EffortBridge(), dropdownSelector: "div.current-model",
            vendor: .kimi,
            models: [WebProviderModel(name: "K3")],
            effortDropdownSelector: ".effort-item .effort-value")
        #expect(models.count == 1)
        #expect(models.first?.isSelectable == true)
        #expect(models.first?.availableEfforts.isEmpty == false)
        #expect(models.first?.parameterProfile.availableKeys == ["temperature"])
    }

    // MARK: - discoverParameterProfile

    @Test("discoverParameterProfile: JS-снимок параметров и отказы")
    func discoverParameterProfileBranches() async {
        final class ProfileBridge: BrowserAutomationBridge {
            var scriptResult: Any? = #"{"keys":["temperature","topP"],"labels":["Temperature","Top P"],"temperature":0.5,"maxTokens":1024,"topP":0.8}"#
            func navigate(to url: String) async throws {}
            func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
            func click(selector: String) async throws {}
            func readText(selector: String) async throws -> String { "" }
            func exists(selector: String) async throws -> Bool { false }
            func pageText() async throws -> String { "" }
            func currentURL() async throws -> String { "" }
            func cookies() async throws -> [BrowserCookie] { [] }
            func setCookies(_ cookies: [BrowserCookie]) async throws {}
            func setLocalStorage(_ values: [String: String]) async throws {}
            func screenshot(selector: String?) async throws -> Data { Data() }
            func stopGeneration() async throws {}
            func wait(ms: Int) async {}
            func waitForSelector(selector: String, timeout: Int) async throws {}
            func readModelItems(modelItemSelector: String) async throws -> [String] { [] }
            func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem] { [] }
            func clickVisibleTextExact(selector: String, text: String) async throws -> Bool { false }
            func readVisibleModelCandidates() async throws -> [WebModelDOMItem] { [] }
            func evaluateJS(_ script: String) async throws -> Any? { scriptResult }
        }

        let full = ProfileBridge()
        let profile = await WebModelDiscovery.discoverParameterProfile(using: full)
        #expect(profile.availableKeys == ["temperature", "topP"])
        #expect(profile.values.temperature == 0.5)
        #expect(profile.values.maxTokens == 1024)
        #expect(profile.values.topP == 0.8)

        // evaluateJS вернул nil — дефолтный профиль.
        let nilResult = ProfileBridge()
        nilResult.scriptResult = nil
        let fallback = await WebModelDiscovery.discoverParameterProfile(using: nilResult)
        #expect(fallback.availableKeys.isEmpty)

        // evaluateJS вернул не-JSON — тоже дефолт.
        let garbage = ProfileBridge()
        garbage.scriptResult = "not a json"
        let garbageProfile = await WebModelDiscovery.discoverParameterProfile(using: garbage)
        #expect(garbageProfile.availableKeys.isEmpty)
        #expect(garbageProfile.values.isCustomized == false)
    }

    @Test("discoverAllModels: начальный список + рекурсия по кнопке «ещё»")
    func discoverAllModelsBounded() async {
        final class ExpandableBridge: BrowserAutomationBridge {
            var expansions = 0
            func navigate(to url: String) async throws {}
            func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
            func click(selector: String) async throws {}
            func clickByText(selector: String, text: String) async throws -> Bool { false }
            func readText(selector: String) async throws -> String { "K3" }
            func exists(selector: String) async throws -> Bool { true }
            func pageText() async throws -> String { "" }
            func currentURL() async throws -> String { "https://kimi.moonshot.cn/" }
            func cookies() async throws -> [BrowserCookie] { [] }
            func setCookies(_ cookies: [BrowserCookie]) async throws {}
            func setLocalStorage(_ values: [String: String]) async throws {}
            func screenshot(selector: String?) async throws -> Data { Data() }
            func stopGeneration() async throws {}
            func wait(ms: Int) async {}
            func waitForSelector(selector: String, timeout: Int) async throws {}
            func readModelItems(modelItemSelector: String) async throws -> [String] { [] }
            func readModelCandidates(modelItemSelector: String) async throws -> [WebModelDOMItem] { [] }
            func clickVisibleTextExact(selector: String, text: String) async throws -> Bool {
                // Один уровень раскрытия: «Показать ещё» добавляет K3 Swarm.
                if text == "Expand more models", expansions < 1 {
                    expansions += 1
                    return true
                }
                return false
            }
            func readVisibleModelCandidates() async throws -> [WebModelDOMItem] {
                let names = expansions == 0 ? ["K3"] : ["K3", "K3 Swarm"]
                return names.map { WebModelDOMItem(label: $0, identity: $0, isVisible: true,
                                                  isSelectable: true, isDisabled: false,
                                                  isLeaf: true, sourceSelector: "div.model-item",
                                                  fullText: nil) }
            }
            func evaluateJS(_ script: String) async throws -> Any? { nil }
            // Отпечаток меняется после раскрытия — иначе цикл не видит прогресс.
            func responseFingerprint(selector: String) async throws -> String {
                "level-\(expansions)"
            }
        }

        let models = await WebModelDiscovery.discoverAllModels(
            using: ExpandableBridge(),
            dropdownSelector: "div.current-model",
            vendor: .kimi,
            maxExpansionDepth: 2)
        #expect(models?.map(\.name) == ["K3", "K3 Swarm"])
    }
}