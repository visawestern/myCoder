import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ветви `WebChatDriver+ModelInjection` — инъекция модели/effort через фейковый
/// `BrowserAutomationBridge`. В существующих тестах она намеренно выключена,
/// поэтому весь файл был непокрыт. Здесь инъекция включена, мост запрограммирован.
@MainActor
@Suite("WebChatDriver — инъекция модели/effort", .serialized)
struct WebChatDriverModelInjectionTests {

    private struct NoopExecutor: WebToolExecutor {
        func execute(_ call: WebToolCall) async -> String { "" }
        func execute(_ call: WebToolCall, userApproved: Bool) async -> String { "" }
    }

    /// Минимальный мост: читает текст по селектору, записывает действия.
    private final class InjectionBridge: BrowserAutomationBridge, @unchecked Sendable {
        var textBySelector: [String: String] = [:]
        var existsSelectors: Set<String> = []
        var exactMatch = true
        var current = "https://kimi.com/chat/1"
        var navigated: [String] = []
        var waitedMs: [Int] = []
        var clickedSelectors: [String] = []
        var clickExactCalls: [(selector: String, text: String)] = []

        func navigate(to url: String) async throws { navigated.append(url); current = url }
        func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
        func click(selector: String) async throws { clickedSelectors.append(selector) }
        func readText(selector: String) async throws -> String { textBySelector[selector] ?? "" }
        func exists(selector: String) async throws -> Bool { existsSelectors.contains(selector) }
        func pageText() async throws -> String { "" }
        func currentURL() async throws -> String { current }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func setLocalStorage(_ values: [String: String]) async throws {}
        func screenshot(selector: String?) async throws -> Data { Data() }
        func wait(ms: Int) async { waitedMs.append(ms) }
        func waitForSelector(selector: String, timeout: Int) async throws {} // тест-фейк: мгновенно
        func evaluateJS(_ script: String) async throws -> Any? { nil }
        @discardableResult
        func clickVisibleTextExact(selector: String, text: String) async throws -> Bool {
            clickExactCalls.append((selector, text))
            return exactMatch
        }
    }

    private func makeDriver(bridge: InjectionBridge, vendor: WebChatVendor,
                            selectedModel: String = "K2",
                            customSelector: String? = "button.model",
                            discovered: [WebProviderModel] = []) -> WebChatDriver {
        var config = WebProviderConfig(vendor: vendor, acknowledgedToS: true)
        config.selectedModel = selectedModel
        config.customModelSelector = customSelector
        config.discoveredModels = discovered
        return WebChatDriver(
            bridge: bridge, executor: NoopExecutor(),
            selectors: WebVendorSelectors(input: "textarea", sendButton: "button.send",
                                          responseContainer: "div.response", stopButton: "button.stop"),
            config: config, projectRoot: "/tmp", accessLevel: .fullAccess
        )
    }

    @Test("нет селектора модели — отказ до отправки")
    func noModelSelectorBlocks() async {
        let bridge = InjectionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .custom,
                                selectedModel: "X", customSelector: nil)
        var events: [WebChatEvent] = []
        let ok = await driver.injectModelAndEffort(emit: { events.append($0) })
        #expect(ok == false)
        #expect(events.contains { event in
            if case .modelInjectionFailed(let msg) = event { return msg.contains("No model selector") }
            return false
        })
    }

    @Test("kimi: модель уже активна (точное совпадение) — без открытия меню")
    func kimiAlreadyActiveExact() async {
        let bridge = InjectionBridge()
        bridge.textBySelector[".current-model .model-name .name"] = " K2 "
        let driver = makeDriver(bridge: bridge, vendor: .kimi, selectedModel: "K2")
        var events: [WebChatEvent] = []
        let ok = await driver.injectModelAndEffort(emit: { events.append($0) })
        #expect(ok == true)
        #expect(bridge.waitedMs.contains(200))
        #expect(bridge.clickedSelectors.isEmpty)
        #expect(events.isEmpty)
    }

    @Test("пункт меню не найден — честный отказ с закрытием меню")
    func modelNotFoundClosesMenu() async {
        let bridge = InjectionBridge()
        bridge.exactMatch = false
        bridge.existsSelectors.insert("button.model") // контрол есть, пункт меню — нет
        let driver = makeDriver(bridge: bridge, vendor: .kimi, selectedModel: "K3")
        var events: [WebChatEvent] = []
        let ok = await driver.injectModelAndEffort(emit: { events.append($0) })
        #expect(ok == false)
        #expect(events.contains { event in
            if case .modelInjectionFailed(let msg) = event { return msg.contains("was not found") }
            return false
        })
        #expect(bridge.clickedSelectors.contains("button.model"))
    }

    @Test("injectParameters: кастомные параметры и profile с ключами —script без падения")
    func injectParametersCustomized() async {
        let bridge = InjectionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi)
        let params = ModelCallParameters(temperature: 0.7, maxTokens: 1024, topP: 0.9)
        let profile = WebModelParameterProfile(
            availableKeys: ["temperature", "max_tokens", "top_p"],
            labels: ["Temperature", "Max tokens", "Top P"],
            values: params
        )
        await driver.injectParameters(params, profile: profile)
        // Фейк evaluateJS возвращает nil — инъекция честно no-op, без краша.
    }

    @Test("injectParameters: пустой profile — мгновенный возврат")
    func injectParametersEmptyProfile() async {
        let bridge = InjectionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi)
        let params = ModelCallParameters(temperature: 0.7)
        await driver.injectParameters(params, profile: WebModelParameterProfile())
        #expect(bridge.clickedSelectors.isEmpty, "пустой профиль — ни одного клика")
    }

    @Test("ChatGPT Auto: при отсутствии контрола инъекция модели не блокирует отправку")
    func chatGPTAutoBypass() async {
        let bridge = InjectionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .chatgpt,
                                selectedModel: "ChatGPT Auto (Reasoning)",
                                customSelector: "does-not-exist")
        var events: [WebChatEvent] = []
        _ = await driver.injectModelAndEffort(emit: { events.append($0) })
        // autoModelBypass срабатывает только если openedSelector == nil.
        #expect(!events.contains { event in
            if case .modelInjectionFailed(let msg) = event {
                return msg.contains("page model control is unavailable")
            }
            return false
        })
    }
}
