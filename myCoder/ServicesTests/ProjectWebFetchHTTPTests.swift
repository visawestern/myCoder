import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// `fetchWebPage` против изолированного `URLProtocol`-фейка: реальный разбор
/// HTTP-ответа и текста, без сети. Уникальный host исключает гонку с другими
/// suite'ами, register/unregister-class symmetric.
@Suite("ProjectWebToolExecutor — web_fetch HTTP branches", .serialized)
struct ProjectWebFetchHTTPTests {

    private final class Stub: URLProtocol {
        static var host = ""
        static var reply: (code: Int, body: Data)?

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host == host
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let reply = Self.reply, let url = request.url else {
                client?.urlProtocol(self, didFailWithError: NSError(domain: "stub", code: 1))
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: reply.code,
                                           httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .allowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func session(host: String) -> URLSession {
        Stub.host = host
        Stub.reply = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Stub.self]
        return URLSession(configuration: config)
    }

    private func executor() -> ProjectWebToolExecutor {
        ProjectWebToolExecutor(projectRoot: NSTemporaryDirectory(), accessLevel: .fullAccess)
    }

    @Test("web_fetch: 200 HTML → чистый текст, 404/503 и пустой body — честные ошибки")
    func fetchBranches() async {
        let host = "fetch-stub-\(UUID().uuidString).test"
        URLProtocol.registerClass(Stub.self)
        defer { URLProtocol.unregisterClass(Stub.self) }
        let session = self.session(host: host)
        let url = "https://\(host)/page"
        let exec = executor()

        Stub.reply = (200, Data("<html><body><h1>Hello</h1><p>World</p></body></html>".utf8))
        let ok = await exec.fetchWebPage(urlString: url, session: session)
        #expect(ok.contains("Hello"), "got: \(ok)")
        #expect(ok.contains("World"))
        #expect(!ok.contains("<h1>"))

        Stub.reply = (404, Data("missing".utf8))
        #expect(await exec.fetchWebPage(urlString: url, session: session).contains("HTTP 404"))

        // Любые байты декодируются как ISO-Latin-1, поэтому ветка
        // "undecodable" недостижима; проверяем остальные HTTP-ошибки.
        Stub.reply = (503, Data("busy".utf8))
        #expect(await exec.fetchWebPage(urlString: url, session: session)
            .contains("HTTP 503"))

        Stub.reply = (200, Data("   \n\t".utf8))
        #expect(await exec.fetchWebPage(urlString: url, session: session)
            .contains("no readable text"))
    }

    @Test("web_fetch: limit обрезает текст и добавляет mark")
    func fetchLimit() async {
        let host = "fetch-stub-\(UUID().uuidString).test"
        URLProtocol.registerClass(Stub.self)
        defer { URLProtocol.unregisterClass(Stub.self) }
        let session = self.session(host: host)
        Stub.reply = (200, Data(String(repeating: "a", count: 200).utf8))
        let text = await executor().fetchWebPage(
            urlString: "https://\(host)/page", limit: 20, session: session)
        #expect(text.count < 200)
        #expect(text.contains("truncated"))
    }
}
