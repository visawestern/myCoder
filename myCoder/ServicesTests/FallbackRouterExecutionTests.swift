import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие исполнения `FallbackRouter`: `resolve` (все маршруты, открытые
/// circuit breaker), `tryDirectAPI`/`trySmartElement`, `execute` для всех
/// четырёх типов маршрутов и краевые случаи (cookies бросают, ввод/клик
/// бросают, браузерная автоматизация без подтверждения отправки).
///
/// Входы: скриптованный мост (отвечает фиксированными JSON), локальный
/// python3-сервер для прямого API. Выходы: маршруты, SendResult, SendAttempt.
/// Глобальная персистентность circuit breaker выключена.
@Suite("FallbackRouter — исполнение маршрутов", .serialized)
struct FallbackRouterExecutionTests {

    // MARK: - скриптованный мост

    private final class ScriptedBridge: BrowserAutomationBridge, @unchecked Sendable {
        var capturedRequestsJSON = "[]"
        var domElementsJSON = "[]"
        var urlValue = "https://chat.example.com/"
        var clickChangesURL = false
        var cookieError = false
        var typeTextThrows = false
        var clickThrows = false
        var findInputSelectorResponse: String? = nil
        var waitForSendEnabledResult: Any? = true
        var sendButtonExistsAfterClick = false

        func navigate(to url: String) async throws {}

        func typeText(_ text: String, into selector: String,
                      humanized: Bool, pressEnter: Bool) async throws {
            if typeTextThrows {
                throw NSError(domain: "test", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "type boom"])
            }
        }

        func click(selector: String) async throws {
            if clickThrows {
                throw NSError(domain: "test", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "click boom"])
            }
            if clickChangesURL {
                urlValue = "https://chat.example.com/c/abcdefgh"
            }
            sendButtonExistsAfterClick = false
        }

        func readText(selector: String) async throws -> String { "" }

        func exists(selector: String) async throws -> Bool {
            sendButtonExistsAfterClick
        }

        func pageText() async throws -> String { "" }

        func currentURL() async throws -> String { urlValue }

        func cookies() async throws -> [BrowserCookie] {
            if cookieError {
                throw NSError(domain: "test", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "cookie boom"])
            }
            return []
        }

        func setCookies(_ cookies: [BrowserCookie]) async throws {}

        func screenshot(selector: String?) async throws -> Data { Data() }

        func wait(ms: Int) async {}

        func evaluateJS(_ script: String) async throws -> Any? {
            if script.contains("!== null") {
                // findInputElement: "document.querySelector('...') !== null"
                return findInputSelectorResponse ?? "false"
            }
            if script.contains("window.__mycoder_requests") {
                return capturedRequestsJSON
            }
            if script.contains("window.__mycoder_responses") {
                return "[]"
            }
            if script.contains("el.matches") {
                // SendSubmissionPolicy.waitForSendEnabled
                return waitForSendEnabledResult
            }
            if script.contains("document.querySelectorAll(") {
                // SmartElementFinder.analyzeDOM
                return domElementsJSON
            }
            return nil
        }
    }

    // MARK: - окружение

    private struct Server {
        let process: Process
        let port: Int
        let directory: URL
    }

    private let serverScript = """
    import json, sys
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass
        def do_POST(self):
            length = int(self.headers.get("Content-Length", 0))
            self.rfile.read(length)
            body = json.dumps({"text": "ok"}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    server = HTTPServer(("127.0.0.1", int(sys.argv[1])), H)
    with open(sys.argv[2], "w") as handle:
        handle.write(str(server.server_address[1]))
    server.serve_forever()
    """

    private func startServer() throws -> Server {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-fb-\(UUID().uuidString)",
                                    isDirectory: true)
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("server.py")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let portFile = directory.appendingPathComponent("port.txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path, "0", portFile.path]
        process.standardError = Pipe()
        try process.run()
        var port = 0
        for _ in 0..<100 where port == 0 {
            if let text = try? String(contentsOf: portFile, encoding: .utf8),
               let parsed = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                port = parsed
            } else {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        if port == 0 {
            process.terminate()
            process.waitUntilExit()
            throw ServerError.portNotAnnounced
        }
        return Server(process: process, port: port, directory: directory)
    }

    private enum ServerError: Error { case portNotAnnounced }

    private func stop(_ server: Server) {
        server.process.terminate()
        server.process.waitUntilExit()
        try? FileManager.default.removeItem(at: server.directory)
    }

    private func endpoint(url: String) -> ChatAPIEndpoint {
        ChatAPIEndpoint(
            url: url,
            method: "POST",
            headers: ["Content-Type": "application/json"],
            bodyTemplate: "{\"message\": \"{{message}}\"}",
            isStreaming: false,
            contentType: "application/json",
            authLocation: nil,
            authToken: nil)
    }

    private func makeConfig() -> WebProviderConfig {
        var config = WebProviderConfig(id: "w1", vendor: .kimi)
        config.chatURL = "https://chat.example.com/"
        return config
    }

    private func resetCircuitBreakers() {
        for method in ["directAPI", "smartElement", "browserAutomation"] {
            FallbackRouter.resetCircuitBreaker(method: method)
        }
    }

    // MARK: - resolve

    @Test("resolve: все circuit открыты → .none")
    func resolveNoneWhenAllCircuitsOpen() async {
        FallbackRouter.disablePersistenceForTesting()
        defer { FallbackRouter.enablePersistenceForTesting() }
        resetCircuitBreakers()
        for method in ["directAPI", "smartElement", "browserAutomation"] {
            for _ in 0..<3 {
                FallbackRouter.recordAttemptForTesting(method: method, success: false)
            }
            FallbackRouter.setLastFailureTimeForTesting(method: method, time: Date())
        }
        let bridge = ScriptedBridge()
        let route = await FallbackRouter.resolve(vendor: .kimi,
                                                 message: "hi",
                                                 bridge: bridge)
        #expect(route == .none)
    }

    @Test("resolve: ничего не найдено → .browserAutomation")
    func resolveFallsBackToBrowserAutomation() async {
        FallbackRouter.disablePersistenceForTesting()
        defer { FallbackRouter.enablePersistenceForTesting() }
        resetCircuitBreakers()
        let bridge = ScriptedBridge()
        let route = await FallbackRouter.resolve(vendor: .kimi,
                                                 message: "hi",
                                                 bridge: bridge)
        #expect(route == .browserAutomation)
    }

    @Test("resolve: захвачен POST с полем message → .directAPI")
    func resolveFindsDirectEndpoint() async {
        FallbackRouter.disablePersistenceForTesting()
        defer { FallbackRouter.enablePersistenceForTesting() }
        resetCircuitBreakers()
        let bridge = ScriptedBridge()
        bridge.capturedRequestsJSON = """
        [{"url":"https://example.com/api/chat","method":"POST","requestID":"r1",
          "headers":{"Content-Type":"application/json","Authorization":"Bearer tok"},
          "body":"{\\"message\\": \\"\\"}"}]
        """
        let route = await FallbackRouter.resolve(vendor: .kimi,
                                                 message: "hi",
                                                 bridge: bridge)
        guard case .directAPI(let endpoint) = route else {
            Issue.record("ожидался .directAPI, получен \(route)")
            return
        }
        #expect(endpoint.url == "https://example.com/api/chat")
        #expect(endpoint.authLocation == "Authorization")
        #expect(endpoint.authToken == "tok")
    }

    @Test("resolve: directAPI открыт, но smartElement открыт → .none")
    func resolveSkipsOpenCircuits() async {
        FallbackRouter.disablePersistenceForTesting()
        defer { FallbackRouter.enablePersistenceForTesting() }
        resetCircuitBreakers()
        for method in ["directAPI", "smartElement", "browserAutomation"] {
            for _ in 0..<3 {
                FallbackRouter.recordAttemptForTesting(method: method, success: false)
            }
            FallbackRouter.setLastFailureTimeForTesting(method: method, time: Date())
        }
        let bridge = ScriptedBridge()
        bridge.capturedRequestsJSON = """
        [{"url":"https://example.com/api/chat","method":"POST","requestID":"r1",
          "headers":{"Content-Type":"application/json"},
          "body":"{\\"message\\": \\"\\"}"}]
        """
        let route = await FallbackRouter.resolve(vendor: .chatgpt,
                                                 message: "hi",
                                                 bridge: bridge)
        #expect(route == .none)
    }

    // MARK: - tryDirectAPI / trySmartElement

    @Test("tryDirectAPI: endpoint найден и не найден")
    func tryDirectAPICases() async {
        let bridge = ScriptedBridge()
        bridge.capturedRequestsJSON = """
        [{"url":"https://example.com/api/chat","method":"POST","requestID":"r1",
          "headers":{"Content-Type":"application/json"},
          "body":"{\\"message\\": \\"\\"}"}]
        """
        let found = await FallbackRouter.tryDirectAPI(vendor: .kimi, bridge: bridge)
        #expect(found?.url == "https://example.com/api/chat")

        bridge.capturedRequestsJSON = "[]"
        let missing = await FallbackRouter.tryDirectAPI(vendor: .kimi, bridge: bridge)
        #expect(missing == nil)
    }

    @Test("trySmartElement: каждый тип элемента даёт описание и nil при пустом DOM")
    func trySmartElementAllTypes() async {
        let bridge = ScriptedBridge()
        for element in ElementType.allCases {
            if element == .unknown { continue }
            let selector = await FallbackRouter.trySmartElement(
                vendor: .kimi, bridge: bridge, element: element)
            #expect(selector == nil)
        }
    }

    // MARK: - execute: .none

    @Test("execute: .none → пустой результат")
    func executeNone() async {
        let result = await FallbackRouter.execute(
            route: .none, message: "hi", bridge: ScriptedBridge(),
            config: makeConfig())
        #expect(!result.success)
        #expect(result.attempts.isEmpty)
        #expect(result.winningMethod == nil)
        #expect(result.response == nil)
    }

    // MARK: - execute: .directAPI

    @Test("execute: directAPI — cookies бросают → failure")
    func executeDirectAPICookieFailure() async {
        let bridge = ScriptedBridge()
        bridge.cookieError = true
        let result = await FallbackRouter.execute(
            route: .directAPI(endpoint(url: "https://example.com/api/chat")),
            message: "hi", bridge: bridge, config: makeConfig())
        #expect(!result.success)
        #expect(result.winningMethod == nil)
        #expect(result.attempts.first?.error?.contains("cookie boom") == true)
    }

    @Test("execute: directAPI — реальный HTTP 200 → success")
    func executeDirectAPISuccess() async throws {
        let server = try startServer()
        defer { stop(server) }
        let bridge = ScriptedBridge()
        let result = await FallbackRouter.execute(
            route: .directAPI(endpoint(url: "http://127.0.0.1:\(server.port)/api/chat")),
            message: "hi", bridge: bridge, config: makeConfig())
        #expect(result.success)
        #expect(result.winningMethod == "directAPI")
        #expect(result.attempts.first?.success == true)
        #expect(result.response?.contains("ok") == true)
    }

    @Test("execute: directAPI — недоступный URL → network failure")
    func executeDirectAPINetworkFailure() async {
        let bridge = ScriptedBridge()
        let result = await FallbackRouter.execute(
            route: .directAPI(endpoint(url: "http://127.0.0.1:1/api/chat")),
            message: "hi", bridge: bridge, config: makeConfig())
        #expect(!result.success)
        #expect(result.attempts.first?.success == false)
    }

    // MARK: - execute: .smartElement

    @Test("execute: smartElement — успех")
    func executeSmartElementSuccess() async {
        let bridge = ScriptedBridge()
        let result = await FallbackRouter.execute(
            route: .smartElement("button.send", .sendButton),
            message: "hi", bridge: bridge, config: makeConfig())
        #expect(result.success)
        #expect(result.winningMethod == "smartElement")
        #expect(result.attempts.first?.confidence == 0.7)
    }

    @Test("execute: smartElement — typeText бросает → failure")
    func executeSmartElementTypeFailure() async {
        let bridge = ScriptedBridge()
        bridge.typeTextThrows = true
        let result = await FallbackRouter.execute(
            route: .smartElement("button.send", .sendButton),
            message: "hi", bridge: bridge, config: makeConfig())
        #expect(!result.success)
        #expect(result.attempts.first?.error?.contains("type boom") == true)
    }

    @Test("execute: smartElement — click бросает → failure")
    func executeSmartElementClickFailure() async {
        let bridge = ScriptedBridge()
        bridge.clickThrows = true
        let result = await FallbackRouter.execute(
            route: .smartElement("button.send", .sendButton),
            message: "hi", bridge: bridge, config: makeConfig())
        #expect(!result.success)
        #expect(result.attempts.first?.error?.contains("click boom") == true)
    }

    // MARK: - execute: .browserAutomation

    @Test("execute: browserAutomation — успех с подтверждением по URL")
    func executeBrowserAutomationSuccess() async {
        let bridge = ScriptedBridge()
        bridge.sendButtonExistsAfterClick = true
        bridge.clickChangesURL = true
        let result = await FallbackRouter.execute(
            route: .browserAutomation, message: "hi",
            bridge: bridge, config: makeConfig())
        #expect(result.success)
        #expect(result.winningMethod == "browserAutomation")
        #expect(result.attempts.first?.confidence == 0.5)
    }

    @Test("execute: browserAutomation — ввод не появился → failure")
    func executeBrowserAutomationNoInput() async {
        let bridge = ScriptedBridge()
        bridge.sendButtonExistsAfterClick = false
        let result = await FallbackRouter.execute(
            route: .browserAutomation, message: "hi",
            bridge: bridge, config: makeConfig())
        #expect(!result.success)
        // При существующей кнопке ввода — ошибка «chat input never appeared».
        #expect(result.attempts.first?.error?.contains("never appeared") == true)
    }
}
