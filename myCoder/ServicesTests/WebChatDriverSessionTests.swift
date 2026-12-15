import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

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

    enum BridgeError: Error {
        case scripted
    }

    struct NoopExecutor: WebToolExecutor {
        func execute(_ call: WebToolCall) async -> String { "" }
        func execute(_ call: WebToolCall, userApproved: Bool) async -> String { "" }
    }

    /// Мост с программируемыми ответами. Все вызовы записываются, чтобы
    /// проверять не только результат, но и последовательность действий.
    final class SessionBridge: BrowserAutomationBridge, @unchecked Sendable {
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

    func makeDriver<B: BrowserAutomationBridge>(bridge: B,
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
    final class ChatIDBridge: BrowserAutomationBridge, @unchecked Sendable {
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
}
