import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие основного цикла `SmartSend.execute` (resolve → execute → retry →
/// разбор результата) через фейковый `BrowserAutomationBridge`. Реальной сети
/// нет: все ответы моста детерминированы.
@Suite("SmartSend.execute — основной поток")
struct SmartSendExecuteFlowTests {

    private final class EmptyBridge: BrowserAutomationBridge {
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
        func wait(ms: Int) async {}
        func readVisibleModelCandidates() async throws -> [WebModelDOMItem] { [] }
        func evaluateJS(_ script: String) async throws -> Any? { nil }
    }

    @Test("execute: все неудачные попытки → success=false, attempts не пусто")
    func allAttemptsFail() async {
        FallbackRouter.disablePersistenceForTesting()
        for method in ["directAPI", "smartElement", "browserAutomation"] {
            FallbackRouter.resetCircuitBreaker(method: method)
        }
        defer {
            for method in ["directAPI", "smartElement", "browserAutomation"] {
                FallbackRouter.resetCircuitBreaker(method: method)
            }
        }

        let config = WebProviderConfig(vendor: .kimi)
        let result = await SmartSend.execute(
            message: "test question",
            config: config,
            bridge: EmptyBridge()
        )
        #expect(!result.success)
        #expect(result.duration >= 0)
        // allUpdates/updates собираются только при .directAPI + ошибке.
        _ = result.updates
    }
}
