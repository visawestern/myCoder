import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие WebChatDriver+Session.effortCandidates — соответствие уровней
/// усилия вендор-специфичным меткам (чистая функция, зависит только от vendor).
@MainActor
@Suite("WebChatDriver.effortCandidates — метки уровней усилия")
struct WebChatDriverEffortCandidatesTests {

    private func candidates(for vendor: WebChatVendor) -> (WebEffort) -> [String]? {
        let config = WebProviderConfig(vendor: vendor)
        let driver = WebChatDriver(
            bridge: PlaceholderBridge(),
            executor: PlaceholderExecutor(),
            selectors: WebVendorSelectors(input: "i", sendButton: "s", responseContainer: "r", stopButton: "t"),
            config: config,
            projectRoot: "/tmp",
            accessLevel: .fullAccess
        )
        return { driver.effortCandidates(for: $0) }
    }

    @Test("kimi: китайские метки")
    func kimiCandidates() {
        let c = candidates(for: .kimi)
        #expect(c(.low) == ["快"])
        #expect(c(.medium) == ["标准"])
        #expect(c(.high) == ["深度思考"])
    }

    @Test("qwen: английские метки первыми, китайские фолбэками")
    func qwenCandidates() {
        let c = candidates(for: .qwen)
        #expect(c(.low) == ["Fast", "快"])
        #expect(c(.medium) == ["Auto", "标准"])
        #expect(c(.high) == ["Think", "深度思考"])
    }

    @Test("chatgpt: lowercase-метки")
    func chatgptCandidates() {
        let c = candidates(for: .chatgpt)
        #expect(c(.low) == ["low"])
        #expect(c(.medium) == ["medium"])
        #expect(c(.high) == ["high"])
    }

    @Test("claude: многоязычные метки")
    func claudeCandidates() {
        let c = candidates(for: .claude)
        #expect(c(.low) == ["Low", "Низкий"])
        #expect(c(.medium) == ["Medium", "Средний"])
        #expect(c(.high) == ["Max", "High", "Высокий", "Максимум"])
    }

    @Test("custom: nil (нет каталога)")
    func customCandidates() {
        let c = candidates(for: .custom)
        #expect(c(.low) == nil)
        #expect(c(.medium) == nil)
        #expect(c(.high) == nil)
    }
}

/// Минимальный bridge-заглушка (effortCandidates не обращается к мосту).
private struct PlaceholderBridge: BrowserAutomationBridge {
    func navigate(to url: String) async throws {}
    func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
    func click(selector: String) async throws {}
    func readText(selector: String) async throws -> String { "" }
    func exists(selector: String) async throws -> Bool { false }
    func pageText() async throws -> String { "" }
    func currentURL() async throws -> String { "https://example.com" }
    func cookies() async throws -> [BrowserCookie] { [] }
    func setCookies(_ cookies: [BrowserCookie]) async throws {}
    func screenshot(selector: String?) async throws -> Data { Data() }
    func wait(ms: Int) async {}
}

/// Минимальный executor-заглушка.
private struct PlaceholderExecutor: WebToolExecutor {
    func execute(_ call: WebToolCall) async -> String { "" }
    func execute(_ call: WebToolCall, userApproved: Bool) async -> String { "" }
}
