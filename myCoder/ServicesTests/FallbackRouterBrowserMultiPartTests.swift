import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `FallbackRouter.executeBrowserAutomation`: continuation-
/// part путь (сообщение >3800 байт режется на части). Fake bridge эмулирует
/// успешную отправку каждой части по URL-изменению. Без сети/настоящего браузера.
@Suite("FallbackRouter browser automation — многочастные сообщения")
struct FallbackRouterBrowserMultiPartTests {

    private final class MultiPartBridge: BrowserAutomationBridge, @unchecked Sendable {
        var clicks = 0

        func navigate(to url: String) async throws {}
        func typeText(_ text: String, into selector: String, humanized: Bool, pressEnter: Bool) async throws {}
        func click(selector: String) async throws { clicks += 1 }
        func clickByText(selector: String, text: String) async throws -> Bool { false }
        func readText(selector: String) async throws -> String { "" }
        func exists(selector: String) async throws -> Bool { true }
        func pageText() async throws -> String { "" }
        func currentURL() async throws -> String {
            // После первого клика URL меняется → submission detected.
            clicks > 0 ? "https://chat.example.com/c/abcdef" : "https://chat.example.com/"
        }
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
        func evaluateJS(_ script: String) async throws -> Any? {
            if script.contains("el.matches") { return true }        // send button enabled
            if script.contains("document.querySelectorAll(") { return true } // composer emptied
            if script.contains("!== null") { return "true" }        // findInputElement
            return nil
        }
    }

    private func makeConfig() -> WebProviderConfig {
        var config = WebProviderConfig(id: "w-multi", vendor: .kimi)
        config.chatURL = "https://chat.example.com/"
        return config
    }

    @Test("executeBrowserAutomation: длинное сообщение режется на части и все отправляются")
    func multiPartSubmission() async {
        let bridge = MultiPartBridge()
        let longMessage = String(repeating: "x", count: 9000)
        let result = await FallbackRouter.executeBrowserAutomation(
            message: longMessage, bridge: bridge, config: makeConfig())
        #expect(result.success)
        #expect(bridge.clicks >= 2)
        #expect(result.error == nil)
        #expect(result.method == "browserAutomation")
    }
}
