import Foundation
import Testing
@testable import myCoder

/// Покрытие NetworkInterceptor.captureRequests/captureResponses/install через
/// скриптованный bridge (JSON из evaluateJS).
@MainActor
@Suite("NetworkInterceptor — capture запросов/ответов через evaluateJS")
struct NetworkInterceptorCaptureTests {

    private final class CaptureBridge: BrowserAutomationBridge {
        var jsResults: [Any?] = []
        var jsIndex = 0
        var scripts: [String] = []
        func evaluateJS(_ script: String) async throws -> Any? {
            scripts.append(script)
            defer { jsIndex += 1 }
            if jsIndex < jsResults.count { return jsResults[jsIndex] }
            return nil
        }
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

    @Test("captureRequests: парсит и сортирует по времени")
    func captureRequestsParsesAndSorts() async {
        let bridge = CaptureBridge()
        let json = """
        [
          {"url":"https://api.example.com/chat","method":"POST","headers":{"Content-Type":"application/json"},"body":"{\\"message\\":\\"hi\\"}","timestamp":"2026-01-01T00:00:02Z","requestID":"r2"},
          {"url":"https://api.example.com/chat","method":"POST","headers":{},"body":null,"timestamp":"2026-01-01T00:00:01Z","requestID":"r1"}
        ]
        """
        bridge.jsResults = [json]
        let requests = await NetworkInterceptor.captureRequests(bridge: bridge)
        #expect(requests.count == 2)
        #expect(requests.first?.requestID == "r1", "сортировка по timestamp")
        #expect(requests[1].requestID == "r2")
        #expect(requests[1].headers["Content-Type"] == "application/json")
        #expect(requests[1].body?.contains("hi") == true)
    }

    @Test("captureRequests: невалидный JSON → пусто")
    func captureRequestsBadJSON() async {
        let bridge = CaptureBridge()
        bridge.jsResults = ["not json"]
        #expect(await NetworkInterceptor.captureRequests(bridge: bridge).isEmpty)
    }

    @Test("captureRequests: nil → пусто")
    func captureRequestsNil() async {
        let bridge = CaptureBridge()
        bridge.jsResults = [nil]
        #expect(await NetworkInterceptor.captureRequests(bridge: bridge).isEmpty)
    }

    @Test("captureRequests: записи без обязательных полей отбрасываются")
    func captureRequestsSkipsIncomplete() async {
        let bridge = CaptureBridge()
        bridge.jsResults = ["""
        [
          {"url":"https://api.example.com/chat","method":"POST","requestID":"ok"},
          {"url":"only-url"}
        ]
        """]
        let requests = await NetworkInterceptor.captureRequests(bridge: bridge)
        #expect(requests.count == 1)
        #expect(requests.first?.requestID == "ok")
    }

    @Test("captureResponses: парсит и сортирует")
    func captureResponsesParses() async {
        let bridge = CaptureBridge()
        bridge.jsResults = ["""
        [
          {"url":"https://api.example.com/chat","status":200,"headers":{"Content-Type":"application/json"},"body":"{}","requestID":"r1","timestamp":"2026-01-01T00:00:02Z"},
          {"url":"https://api.example.com/chat","status":500,"headers":{},"body":null,"requestID":"r0","timestamp":"2026-01-01T00:00:01Z"}
        ]
        """]
        let responses = await NetworkInterceptor.captureResponses(bridge: bridge)
        #expect(responses.count == 2)
        #expect(responses.first?.requestID == "r0")
        #expect(responses[1].status == 200)
        #expect(responses[1].headers["Content-Type"] == "application/json")
    }

    @Test("captureResponses: невалидный JSON → пусто")
    func captureResponsesBadJSON() async {
        let bridge = CaptureBridge()
        bridge.jsResults = ["nope"]
        #expect(await NetworkInterceptor.captureResponses(bridge: bridge).isEmpty)
    }

    @Test("install: вызывает evaluateJS с инжектируемым скриптом")
    func installEvaluatesJS() async {
        let bridge = CaptureBridge()
        await NetworkInterceptor.install(bridge: bridge)
        #expect(bridge.scripts.count == 1)
        #expect(bridge.scripts[0].contains("__mycoder_interceptor_installed"))
        #expect(bridge.scripts[0].contains("XMLHttpRequest"))
        #expect(bridge.scripts[0].contains("window.fetch"))
    }
}
