import Foundation
import Testing
@testable import myCoder

/// Покрытие сессионных операций драйвера веб-чата: новая сессия, чтение
/// идентификатора чата, выбор модели/режима/усилия, стабильность URL и
/// анти-бан задержка.
///
/// Входы: сценарный мост (очереди URL/кликов/JS), конфигурация вендора.
/// Выходы: возвращённые значения, записанные вызовы моста и точные ошибки.
/// Зависимости: только Foundation; production-код не меняется.
@MainActor
@Suite("WebChatDriver+Session — сессии и селекторы")
struct WebChatDriverSessionTests {

    // MARK: - Fixtures

    private enum BridgeError: Error {
        case scripted
    }

    private struct NoopExecutor: WebToolExecutor {
        func execute(_ call: WebToolCall) async -> String { "" }
        func execute(_ call: WebToolCall, userApproved: Bool) async -> String { "" }
    }

    /// Мост с программируемыми ответами. Все вызовы записываются, чтобы
    /// проверять не только результат, но и последовательность действий.
    private final class SessionBridge: BrowserAutomationBridge, @unchecked Sendable {
        var urls: [Result<String, Error>] = []
        var urlGenerator: ((Int) -> Result<String, Error>)?
        private(set) var urlCalls = 0

        var visibleTextQueue: [String: [Bool]] = [:]
        var visibleTextThrowAll = false
        private(set) var visibleTextCalls: [(selector: String, text: String)] = []

        var clickErrors: Set<String> = []
        private(set) var clickCalls: [String] = []

        var byTextQueue: [String: [Bool]] = [:]
        private(set) var byTextCalls: [(selector: String, text: String)] = []

        var evaluateResults: [Any?] = []
        var evaluateThrows = false
        private(set) var evaluateCalls = 0

        private(set) var waitCalls: [Int] = []
        private(set) var waitForSelectorCalls: [(selector: String, timeout: Int)] = []
        var waitForSelectorErrors: Set<String> = []

        func currentURL() async throws -> String {
            let index = urlCalls
            urlCalls += 1
            if let urlGenerator { return try urlGenerator(index).get() }
            if index < urls.count { return try urls[index].get() }
            if let last = urls.last { return try last.get() }
            return ""
        }

        func click(selector: String) async throws {
            clickCalls.append(selector)
            if clickErrors.contains(selector) { throw BridgeError.scripted }
        }

        func clickVisibleTextExact(selector: String, text: String) async throws -> Bool {
            visibleTextCalls.append((selector, text))
            if visibleTextThrowAll { throw BridgeError.scripted }
            var queue = visibleTextQueue[text] ?? []
            let value = queue.isEmpty ? false : queue.removeFirst()
            visibleTextQueue[text] = queue
            return value
        }

        func clickByText(selector: String, text: String) async throws -> Bool {
            byTextCalls.append((selector, text))
            var queue = byTextQueue[text] ?? []
            let value = queue.isEmpty ? false : queue.removeFirst()
            byTextQueue[text] = queue
            return value
        }

        func evaluateJS(_ script: String) async throws -> Any? {
            let index = evaluateCalls
            evaluateCalls += 1
            if evaluateThrows { throw BridgeError.scripted }
            guard index < evaluateResults.count else { return nil }
            return evaluateResults[index]
        }

        func wait(ms: Int) async { waitCalls.append(ms) }

        func waitForSelector(selector: String, timeout: Int) async throws {
            waitForSelectorCalls.append((selector, timeout))
            if waitForSelectorErrors.contains(selector) { throw BridgeError.scripted }
        }

        // Не используются сессионными операциями — детерминированные no-op.
        func navigate(to url: String) async throws {}
        func typeText(_ text: String, into selector: String,
                      humanized: Bool, pressEnter: Bool) async throws {}
        func readText(selector: String) async throws -> String { "" }
        func exists(selector: String) async throws -> Bool { false }
        func pageText() async throws -> String { "" }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func screenshot(selector: String?) async throws -> Data { Data() }
    }

    private func makeDriver<B: BrowserAutomationBridge>(bridge: B,
                            vendor: WebChatVendor,
                            customSelector: String? = nil,
                            toolCallDelayMs: Int = 800,
                            randomUnit: Double = 0.5) -> WebChatDriver {
        WebChatDriver(
            bridge: bridge,
            executor: NoopExecutor(),
            selectors: WebVendorSelectors(input: "i", sendButton: "s",
                                          responseContainer: "r", stopButton: "t"),
            config: WebProviderConfig(vendor: vendor,
                                      toolCallDelayMs: toolCallDelayMs,
                                      customModelSelector: customSelector),
            projectRoot: "/tmp",
            accessLevel: .fullAccess,
            randomUnit: { randomUnit }
        )
    }

    // MARK: - startNewSession

    @Test("startNewSession: первый текст создаёт чат и возвращает URL")
    func startNewSessionFirstText() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/oldchat"),
                       .success("https://kimi.com/chat/oldchat"),
                       .success("https://kimi.com/chat/newchat"),
                       .success("https://kimi.com/chat/newchat")]
        bridge.visibleTextQueue["New Chat"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        let url = try await driver.startNewSession()

        #expect(url == "https://kimi.com/chat/newchat")
        #expect(bridge.visibleTextCalls.count == 1)
        #expect(bridge.visibleTextCalls.first?.text == "New Chat")
        #expect(bridge.visibleTextCalls.first?.selector
                == "button, a, [role='button'], [role='menuitem']")
        #expect(bridge.waitCalls == [2000])
    }

    @Test("startNewSession: клик без смены чата переходит к следующему тексту")
    func startNewSessionSecondText() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/bbbb"),
                       .success("https://kimi.com/chat/bbbb")]
        bridge.visibleTextQueue["New Chat"] = [true]
        bridge.visibleTextQueue["Новый чат"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        let url = try await driver.startNewSession()

        #expect(url == "https://kimi.com/chat/bbbb")
        #expect(bridge.visibleTextCalls.map(\.text) == ["New Chat", "Новый чат"])
        #expect(bridge.waitCalls == [2000, 2000])
    }

    @Test("startNewSession: пустой ID не принимается, спасает catalog-селектор")
    func startNewSessionEmptyIDFallsBackToCatalogSelector() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/")]
        bridge.visibleTextQueue["New Chat"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        let url = try await driver.startNewSession()

        #expect(url == "https://kimi.com/chat/")
        #expect(bridge.visibleTextCalls.map(\.text) == ["New Chat", "Новый чат"])
        #expect(bridge.clickCalls == [".new-chat-btn"])
    }

    @Test("startNewSession: catalog-селектор без эффекта → класс new-chat")
    func startNewSessionClassFallback() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/cccc")]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        let url = try await driver.startNewSession()

        #expect(url == "https://kimi.com/chat/cccc")
        #expect(bridge.clickCalls == [".new-chat-btn", "[class*='new-chat']"])
    }

    @Test("startNewSession: ничего не изменилось — nil")
    func startNewSessionNil() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa")]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        #expect(try await driver.startNewSession() == nil)
        #expect(bridge.clickCalls == [".new-chat-btn", "[class*='new-chat']"])
    }

    @Test("startNewSession: ошибки кликов проглатываются, итог nil")
    func startNewSessionSwallowsClickErrors() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa")]
        bridge.visibleTextThrowAll = true
        bridge.clickErrors = [".new-chat-btn", "[class*='new-chat']"]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        #expect(try await driver.startNewSession() == nil)
        #expect(bridge.visibleTextCalls.count == 2)
        #expect(bridge.clickCalls == [".new-chat-btn", "[class*='new-chat']"])
    }

    @Test("startNewSession: неизвестный вендор — дефолтные тексты")
    func startNewSessionDefaultTexts() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://custom.example/chat/oldid"),
                       .success("https://custom.example/chat/oldid"),
                       .success("https://custom.example/chat/newid"),
                       .success("https://custom.example/chat/newid")]
        bridge.visibleTextQueue["New Chat"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .custom)

        let url = try await driver.startNewSession()

        #expect(url == "https://custom.example/chat/newid")
        #expect(bridge.visibleTextCalls.map(\.text) == ["New Chat"])
    }

    @Test("startNewSession: сбой чтения URL после клика пробрасывается")
    func startNewSessionPropagatesAfterURLFailure() async {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/aaaa"),
                       .success("https://kimi.com/chat/aaaa"),
                       .failure(BridgeError.scripted)]
        bridge.visibleTextQueue["New Chat"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        do {
            _ = try await driver.startNewSession()
            Issue.record("ожидалась ошибка чтения URL")
        } catch {
            #expect(error is BridgeError)
        }
    }

    @Test("startNewSession: сбой чтения до клика не мешает старту")
    func startNewSessionSwallowsBeforeFailures() async throws {
        let bridge = SessionBridge()
        bridge.urls = [.failure(BridgeError.scripted),
                       .failure(BridgeError.scripted),
                       .success("https://kimi.com/chat/newchat"),
                       .success("https://kimi.com/chat/newchat")]
        bridge.visibleTextQueue["New Chat"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        let url = try await driver.startNewSession()

        #expect(url == "https://kimi.com/chat/newchat")
    }

    // MARK: - getCurrentChatID

    @Test("getCurrentChatID: /chat/ и /c/ из URL")
    func chatIDFromURL() async throws {
        let bridge = ChatIDBridge()
        bridge.urls = ["https://kimi.com/chat/abcd1234",
                       "https://chatgpt.com/c/xyz9876",
                       "https://kimi.com/chat/abcd1234?foo=bar",
                       "https://kimi.com/chat/abcd1234/extra"]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        #expect(try await driver.getCurrentChatID() == "abcd1234")
        #expect(try await driver.getCurrentChatID() == "xyz9876")
        #expect(try await driver.getCurrentChatID() == "abcd1234")
        #expect(try await driver.getCurrentChatID() == "abcd1234")
    }

    @Test("getCurrentChatID: короткий сегмент отбрасывается, JS даёт ID")
    func chatIDFromJSString() async throws {
        let bridge = ChatIDBridge()
        bridge.urls = ["https://kimi.com/chat/ab"]
        bridge.evaluateResults = [#"["ab","valid-id-1","x/y"]"#]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        #expect(try await driver.getCurrentChatID() == "valid-id-1")
    }

    @Test("getCurrentChatID: JS-массив и пустой результат")
    func chatIDFromJSArray() async throws {
        let bridge = ChatIDBridge()
        bridge.urls = ["https://kimi.com/", "https://kimi.com/"]
        bridge.evaluateResults = [["ab", "valid-id-2"] as [String], nil]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        #expect(try await driver.getCurrentChatID() == "valid-id-2")
        #expect(try await driver.getCurrentChatID() == nil)
    }

    @Test("getCurrentChatID: нестроковый тип JS и битый JSON — nil")
    func chatIDInvalidJSTypes() async throws {
        let bridge = ChatIDBridge()
        bridge.urls = ["https://kimi.com/", "https://kimi.com/"]
        bridge.evaluateResults = [NSNumber(value: 42), "not json"]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        #expect(try await driver.getCurrentChatID() == nil)
        #expect(try await driver.getCurrentChatID() == nil)
    }

    @Test("getCurrentChatID: URL заканчивается /chat/ — пустой сегмент")
    func chatIDEmptySegment() async throws {
        let bridge = ChatIDBridge()
        bridge.urls = ["https://kimi.com/chat/"]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        #expect(try await driver.getCurrentChatID() == nil)
        #expect(bridge.evaluateCalls == 1)
    }

    @Test("getCurrentChatID: сбой JS пробрасывается")
    func chatIDJSFailure() async {
        let bridge = ChatIDBridge()
        bridge.urls = ["https://kimi.com/"]
        bridge.evaluateThrows = true
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        do {
            _ = try await driver.getCurrentChatID()
            Issue.record("ожидалась ошибка JS")
        } catch {
            #expect(error is BridgeError)
        }
    }

    /// Мост только для ID-тестов: URL-очередь без повторов после конца.
    private final class ChatIDBridge: BrowserAutomationBridge, @unchecked Sendable {
        var urls: [String] = []
        private(set) var urlIndex = 0
        var evaluateResults: [Any?] = []
        var evaluateThrows = false
        private(set) var evaluateCalls = 0

        func currentURL() async throws -> String {
            guard urlIndex < urls.count else { return "" }
            defer { urlIndex += 1 }
            return urls[urlIndex]
        }

        func evaluateJS(_ script: String) async throws -> Any? {
            let index = evaluateCalls
            evaluateCalls += 1
            if evaluateThrows { throw BridgeError.scripted }
            guard index < evaluateResults.count else { return nil }
            return evaluateResults[index]
        }

        func navigate(to url: String) async throws {}
        func typeText(_ text: String, into selector: String,
                      humanized: Bool, pressEnter: Bool) async throws {}
        func click(selector: String) async throws {}
        func readText(selector: String) async throws -> String { "" }
        func exists(selector: String) async throws -> Bool { false }
        func pageText() async throws -> String { "" }
        func cookies() async throws -> [BrowserCookie] { [] }
        func setCookies(_ cookies: [BrowserCookie]) async throws {}
        func screenshot(selector: String?) async throws -> Data { Data() }
        func wait(ms: Int) async {}
        func waitForSelector(selector: String, timeout: Int) async throws {}
    }

    // MARK: - selectModel

    @Test("selectModel: кастомный селектор, ожидание меню и клик по модели")
    func selectModelCustomSelector() async throws {
        let bridge = SessionBridge()
        bridge.visibleTextQueue["model-x"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .custom,
                                customSelector: "  #my-model  ")

        try await driver.selectModel("model-x")

        #expect(bridge.clickCalls == ["  #my-model  "])
        #expect(bridge.waitForSelectorCalls.count == 1)
        #expect(bridge.waitForSelectorCalls.first?.selector
                == "div.model-item, [class*='model-item']")
        #expect(bridge.waitForSelectorCalls.first?.timeout == 5000)
        #expect(bridge.visibleTextCalls.first?.text == "model-x")
        #expect(bridge.waitCalls == [500])
    }

    @Test("selectModel: модель не найдена — modelNotFound")
    func selectModelNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        do {
            try await driver.selectModel("missing-model")
            Issue.record("ожидалась modelNotFound")
        } catch {
            if case WebChatError.modelNotFound(let message) = error {
                #expect(message.contains("missing-model"))
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.clickCalls == [".current-model"])
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectModel: без селектора — noModelSelector, кликов нет")
    func selectModelNoSelector() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .custom)

        do {
            try await driver.selectModel("m")
            Issue.record("ожидалась noModelSelector")
        } catch {
            if case WebChatError.noModelSelector = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.clickCalls.isEmpty)
    }

    @Test("selectModel: ошибка клика пробрасывается")
    func selectModelClickFailure() async {
        let bridge = SessionBridge()
        bridge.clickErrors = ["#sel"]
        let driver = makeDriver(bridge: bridge, vendor: .custom,
                                customSelector: "#sel")

        do {
            try await driver.selectModel("m")
            Issue.record("ожидалась ошибка клика")
        } catch {
            #expect(error is BridgeError)
        }
        #expect(bridge.visibleTextCalls.isEmpty)
    }

    // MARK: - modelSelector

    @Test("modelSelector: custom → catalog → noModelSelector")
    func modelSelectorResolution() throws {
        let customBridge = SessionBridge()
        let custom = makeDriver(bridge: customBridge, vendor: .custom,
                                customSelector: "#custom")
        #expect(try custom.modelSelector() == "#custom")

        // Пустая строка не считается кастомным селектором.
        let emptyBridge = SessionBridge()
        let empty = makeDriver(bridge: emptyBridge, vendor: .kimi,
                               customSelector: "")
        #expect(try empty.modelSelector() == ".current-model")

        let missingBridge = SessionBridge()
        let missing = makeDriver(bridge: missingBridge, vendor: .custom)
        do {
            _ = try missing.modelSelector()
            Issue.record("ожидалась noModelSelector")
        } catch {
            if case WebChatError.noModelSelector = error {
                // ожидаемо
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    // MARK: - selectMode

    @Test("selectMode: qwen — меню режимов и клик")
    func selectModeQwen() async throws {
        let bridge = SessionBridge()
        bridge.byTextQueue["Think"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        try await driver.selectMode("Think")

        #expect(bridge.clickCalls == ["[class*='mode-select']"])
        #expect(bridge.waitForSelectorCalls.first?.selector == ".ant-select-item-option")
        #expect(bridge.byTextCalls.first?.text == "Think")
        #expect(bridge.waitCalls == [500])
    }

    @Test("selectMode: qwen — режим не найден")
    func selectModeQwenNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        do {
            try await driver.selectMode("Image")
            Issue.record("ожидалась modeNotFound")
        } catch {
            if case WebChatError.modeNotFound(let mode) = error {
                #expect(mode == "Image")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectMode: kimi — клик по тексту и ошибка поиска")
    func selectModeKimi() async {
        let successBridge = SessionBridge()
        successBridge.byTextQueue["Agent"] = [true]
        let success = makeDriver(bridge: successBridge, vendor: .kimi)
        try? await success.selectMode("Agent")
        #expect(successBridge.byTextCalls.first?.selector
                == "a, button, [role='button']")
        #expect(successBridge.waitCalls == [500])

        let failureBridge = SessionBridge()
        let failure = makeDriver(bridge: failureBridge, vendor: .kimi)
        do {
            try await failure.selectMode("Agent")
            Issue.record("ожидалась modeNotFound")
        } catch {
            if case WebChatError.modeNotFound(let mode) = error {
                #expect(mode == "Agent")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
    }

    @Test("selectMode: вендор без режимов — только пауза")
    func selectModeDefault() async throws {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .chatgpt)

        try await driver.selectMode("auto")

        #expect(bridge.clickCalls.isEmpty)
        #expect(bridge.byTextCalls.isEmpty)
        #expect(bridge.waitCalls == [500])
    }

    // MARK: - selectThinking

    @Test("selectThinking: qwen — второй кандидат, ошибка ожидания проглочена")
    func selectThinkingQwenSecondLabel() async throws {
        let bridge = SessionBridge()
        bridge.waitForSelectorErrors = [".qwen-chat-v2-dropdown-menu-item, .ant-select-item-option"]
        bridge.byTextQueue["深度思考"] = [true]
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        try await driver.selectThinking(.high)

        #expect(bridge.clickCalls
                == [".qwen-thinking-selector .qwen-chat-v2-dropdown-menu-trigger, .qwen-thinking-selector"])
        #expect(bridge.byTextCalls.map(\.text) == ["Think", "深度思考"])
        #expect(bridge.waitCalls == [500])
    }

    @Test("selectThinking: qwen — ни одна метка не найдена")
    func selectThinkingQwenNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .qwen)

        do {
            try await driver.selectThinking(.high)
            Issue.record("ожидалась effortNotFound")
        } catch {
            if case WebChatError.effortNotFound(let label) = error {
                #expect(label == "Think")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectThinking: kimi — успех и ошибка ожидания меню")
    func selectThinkingKimi() async {
        let successBridge = SessionBridge()
        successBridge.byTextQueue["标准"] = [true]
        let success = makeDriver(bridge: successBridge, vendor: .kimi)
        try? await success.selectThinking(.medium)
        #expect(successBridge.clickCalls == ["[class*='effort']"])
        #expect(successBridge.byTextCalls.first?.selector
                == "[class*='effort-option'], [role='option']")
        #expect(successBridge.waitCalls == [500])

        let failingBridge = SessionBridge()
        failingBridge.waitForSelectorErrors = ["[class*='effort-option'], [role='option']"]
        let failing = makeDriver(bridge: failingBridge, vendor: .kimi)
        do {
            try await failing.selectThinking(.medium)
            Issue.record("ожидалась ошибка ожидания")
        } catch {
            #expect(error is BridgeError)
        }
        #expect(failingBridge.byTextCalls.isEmpty)
    }

    @Test("selectThinking: kimi — метка не найдена")
    func selectThinkingKimiNotFound() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        do {
            try await driver.selectThinking(.high)
            Issue.record("ожидалась effortNotFound")
        } catch {
            if case WebChatError.effortNotFound(let label) = error {
                #expect(label == "深度思考")
            } else {
                Issue.record("неверная ошибка: \(error)")
            }
        }
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("selectThinking: chatgpt и custom — без кликов, только пауза")
    func selectThinkingDefault() async throws {
        let chatGPTBridge = SessionBridge()
        let chatGPT = makeDriver(bridge: chatGPTBridge, vendor: .chatgpt)
        try await chatGPT.selectThinking(.low)
        #expect(chatGPTBridge.clickCalls.isEmpty)
        #expect(chatGPTBridge.waitCalls == [500])

        // custom: effortCandidates == nil → фолбэк на displayName.
        let customBridge = SessionBridge()
        let custom = makeDriver(bridge: customBridge, vendor: .custom)
        try await custom.selectThinking(.medium)
        #expect(customBridge.clickCalls.isEmpty)
        #expect(customBridge.waitCalls == [500])
    }

    // MARK: - waitForPageURLStability

    @Test("waitForPageURLStability: два стабильных чтения завершают ожидание")
    func urlStabilityStable() async {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/x")]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability()

        #expect(bridge.urlCalls == 3)
        #expect(bridge.waitCalls == [300, 300])
    }

    @Test("waitForPageURLStability: меняющийся URL — выход по таймауту")
    func urlStabilityChanging() async {
        let bridge = SessionBridge()
        bridge.urlGenerator = { .success("https://kimi.com/chat/\($0)") }
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability(maxMs: 5)

        #expect(bridge.urlCalls > 3)
        #expect(bridge.waitCalls.count == bridge.urlCalls - 1)
        #expect(bridge.waitCalls.allSatisfy { $0 == 300 })
    }

    @Test("waitForPageURLStability: maxMs=0 — одно чтение без пауз")
    func urlStabilityZeroBudget() async {
        let bridge = SessionBridge()
        bridge.urls = [.success("https://kimi.com/chat/x")]
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability(maxMs: 0)

        #expect(bridge.urlCalls == 1)
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("waitForPageURLStability: сбои чтения считаются стабильными")
    func urlStabilityFailures() async {
        let bridge = SessionBridge()
        bridge.urlGenerator = { _ in .failure(BridgeError.scripted) }
        let driver = makeDriver(bridge: bridge, vendor: .kimi)

        await driver.waitForPageURLStability()

        #expect(bridge.urlCalls == 3)
        #expect(bridge.waitCalls == [300, 300])
    }

    // MARK: - antiBanDelay

    @Test("antiBanDelay: нулевая база — без паузы")
    func antiBanZeroBase() async {
        let bridge = SessionBridge()
        let driver = makeDriver(bridge: bridge, vendor: .kimi,
                                toolCallDelayMs: 0)
        await driver.antiBanDelay()
        #expect(bridge.waitCalls.isEmpty)
    }

    @Test("antiBanDelay: джиттер применяется к базовой задержке")
    func antiBanJitter() async {
        let middleBridge = SessionBridge()
        let middle = makeDriver(bridge: middleBridge, vendor: .kimi,
                                toolCallDelayMs: 1000, randomUnit: 0.5)
        await middle.antiBanDelay()
        #expect(middleBridge.waitCalls == [1000])

        let lowerBridge = SessionBridge()
        let lower = makeDriver(bridge: lowerBridge, vendor: .kimi,
                               toolCallDelayMs: 1000, randomUnit: 0)
        await lower.antiBanDelay()
        #expect(lowerBridge.waitCalls == [800])
    }
}
