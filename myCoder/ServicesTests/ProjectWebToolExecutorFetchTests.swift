import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Сетевые ветви `fetchWebPage` через инъецированную `URLSession`
/// (URLProtocol-фейк, без настоящего HTTP). Сценарий привязан к уникальному
/// хосту теста: parallel-тесты не перезаписывают общее состояние.
@Suite("ProjectWebToolExecutor — web_fetch transport", .serialized)
struct ProjectWebToolExecutorFetchTests {

    private struct Scenario {
        let status: Int
        let body: Data
    }

    private final class FakeFetchProtocol: URLProtocol {
        private static let lock = NSLock()
        private static var scenarios: [String: Scenario] = [:]

        static func register(host: String, status: Int, body: Data) {
            lock.lock()
            scenarios[host] = Scenario(status: status, body: body)
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".fetch.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock()
            let scenario = Self.scenarios[host]
            Self.lock.unlock()
            let response = HTTPURLResponse(
                url: request.url!, statusCode: scenario?.status ?? 200,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: scenario?.body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func fakeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeFetchProtocol.self]
        return URLSession(configuration: config)
    }

    private func executor() -> ProjectWebToolExecutor {
        ProjectWebToolExecutor(projectRoot: "/tmp/mycoder-fetch-\(UUID().uuidString)")
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).fetch.test"
    }

    @Test("200 HTML — чистый текст")
    func fetchHTML() async {
        let h = host()
        FakeFetchProtocol.register(host: h, status: 200,
                                   body: Data("<html><body><p>hello world</p></body></html>".utf8))
        let out = await executor().fetchWebPage(urlString: "http://\(h)/p", session: fakeSession())
        #expect(out.contains("hello world"))
        #expect(!out.contains("<p>"))
    }

    @Test("404 — HTTP-ошибка с кодом")
    func fetch404() async {
        let h = host()
        FakeFetchProtocol.register(host: h, status: 404, body: Data("missing".utf8))
        let out = await executor().fetchWebPage(urlString: "http://\(h)/p", session: fakeSession())
        #expect(out.contains("HTTP 404"))
    }

    @Test("пустой текст — no readable text")
    func fetchEmptyText() async {
        let h = host()
        FakeFetchProtocol.register(host: h, status: 200, body: Data("<html><body></body></html>".utf8))
        let out = await executor().fetchWebPage(urlString: "http://\(h)/p", session: fakeSession())
        #expect(out.contains("no readable text"))
    }

    @Test("limit — усечение с пометкой")
    func fetchTruncated() async {
        let h = host()
        FakeFetchProtocol.register(host: h, status: 200,
                                   body: Data("<p>\(String(repeating: "x", count: 100))</p>".utf8))
        let out = await executor().fetchWebPage(urlString: "http://\(h)/p", limit: 20,
                                                session: fakeSession())
        #expect(out.contains("[truncated: page exceeds 20 chars"))
    }

    @Test("невалидный URL — отказ до сети")
    func fetchInvalidURL() async {
        let out = await executor().fetchWebPage(urlString: "ftp://bad", session: fakeSession())
        #expect(out.contains("error: invalid URL"))
    }
}
