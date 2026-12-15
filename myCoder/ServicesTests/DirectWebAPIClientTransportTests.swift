import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Транспортные ветви `DirectWebAPIClient.send/stream` через инъецированную
/// `URLSession` (URLProtocol-фейк, без сети). Сценарий в уникальном хосте —
/// parallel suite'ы не перезаписывают общее состояние.
@Suite("DirectWebAPIClient — transport (URLSession DI)")
struct DirectWebAPIClientTransportTests {

    private struct Scenario {
        let status: Int
        let body: Data
    }

    private final class FakeDirectProtocol: URLProtocol {
        private static let lock = NSLock()
        private static var scenarios: [String: Scenario] = [:]

        static func register(host: String, status: Int, body: Data) {
            lock.lock()
            scenarios[host] = Scenario(status: status, body: body)
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".direct.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock()
            let scenario = Self.scenarios[host]
            Self.lock.unlock()
            let response = HTTPURLResponse(
                url: request.url!, statusCode: scenario?.status ?? 200,
                httpVersion: "HTTP/1.1", headerFields: ["X-Test": "yes"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: scenario?.body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeDirectProtocol.self]
        return URLSession(configuration: config)
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).direct.test"
    }

    private func endpoint(_ h: String) -> ChatAPIEndpoint {
        ChatAPIEndpoint(url: "https://\(h)/v1/chat", method: "POST",
                        headers: ["Content-Type": "application/json"],
                        bodyTemplate: "{\"message\":\"{{message}}\"}",
                        isStreaming: false, contentType: "application/json",
                        authLocation: nil, authToken: nil)
    }

    @Test("send: 200 + JSON — success, заголовки, wasStreaming=false")
    func sendSuccess() async {
        let h = host()
        FakeDirectProtocol.register(host: h, status: 200, body: Data(#"{"ok":true}"#.utf8))
        let result = await DirectWebAPIClient.send(
            message: "hi", endpoint: endpoint(h), cookies: [], session: session())
        #expect(result.success)
        #expect(result.statusCode == 200)
        #expect(result.response?.contains("ok") == true)
        #expect(result.wasStreaming == false)
        #expect(result.headers["X-Test"] == "yes")
    }

    @Test("send: 500 — честная ошибка HTTP")
    func sendHTTPError() async {
        let h = host()
        FakeDirectProtocol.register(host: h, status: 500, body: Data("boom".utf8))
        let result = await DirectWebAPIClient.send(
            message: "hi", endpoint: endpoint(h), cookies: [], session: session())
        #expect(!result.success)
        #expect(result.statusCode == 500)
        #expect(result.error == "HTTP 500")
    }

    @Test("stream: SSE-дельты и [DONE] — success, wasStreaming=true")
    func streamSSE() async {
        let h = host()
        // Явные \n\n: multiline literal обрезает последний перевод строки,
        // поэтому [DONE] без разделителя не был бы распознан как SSE event.
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\n"
                + "data: [DONE]\n\n"
        FakeDirectProtocol.register(host: h, status: 200, body: Data(sse.utf8))
        var chunks: [SSEEvent] = []
        let result = await DirectWebAPIClient.stream(
            message: "hi", endpoint: endpoint(h), cookies: [], session: session(),
            onChunk: { chunks.append($0) })
        #expect(result.success)
        #expect(result.wasStreaming)
        #expect(chunks.count == 2)
        #expect(chunks.last?.data == "[DONE]")
        #expect(result.response?.contains("Hello") == true)
    }

    @Test("stream: не-ASCII текст не теряется по байту (F-LLM-2)")
    func streamKeepsNonASCII() async {
        let h = host()
        let sse = "data: {\"choices\":[{\"delta\":{\"content\":\"Привет 🔥\"}}]}\n\n"
                + "data: [DONE]\n\n"
        FakeDirectProtocol.register(host: h, status: 200, body: Data(sse.utf8))
        let result = await DirectWebAPIClient.stream(
            message: "hi", endpoint: endpoint(h), cookies: [], session: session(),
            onChunk: { _ in })
        #expect(result.success)
        #expect(result.response?.contains("Привет 🔥") == true,
                "response=\(result.response ?? "nil")")
    }
}
