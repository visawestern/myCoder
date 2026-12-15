import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Транспортные ветви `LiveMCPTokenFetcher` через инъецированную `URLSession`
/// (URLProtocol-фейк, без сети). Уникальный хост на сценарий — parallel suite'ы
/// не перезаписывают состояние.
@Suite("MCP token fetcher — транспортные ветви")
struct MCPTokenFetcherTransportTests {

    private struct Scenario {
        let status: Int
        let body: Data
    }

    private final class FakeTokenProtocol: URLProtocol {
        private static let lock = NSLock()
        private static var scenarios: [String: Scenario] = [:]

        static func register(host: String, status: Int, body: Data) {
            lock.lock(); scenarios[host] = Scenario(status: status, body: body); lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".token.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock(); let scenario = Self.scenarios[host]; Self.lock.unlock()
            let response = HTTPURLResponse(
                url: request.url!, statusCode: scenario?.status ?? 200,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: scenario?.body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func fetcher() -> LiveMCPTokenFetcher {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeTokenProtocol.self]
        return LiveMCPTokenFetcher(session: URLSession(configuration: config))
    }

    private func spec(_ host: String, keys: [String] = ["token", "access_token"]) -> CatalogMCPTokenSpec {
        CatalogMCPTokenSpec(url: "https://\(host)/token", method: "post",
                            body: #"{"grant":"client_credentials"}"#, tokenKeys: keys)
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).token.test"
    }

    @Test("fetchToken: 200 + JSON — первый непустой ключ")
    func fetchSuccess() async throws {
        let h = host()
        FakeTokenProtocol.register(host: h, status: 200,
                                   body: Data(#"{"token":"abc","access_token":"def"}"#.utf8))
        let token = try await fetcher().fetchToken(using: spec(h))
        #expect(token == "abc")
    }

    @Test("fetchToken: 200 + пустое значение ключа → следующий ключ")
    func fetchEmptyKeyFallsThrough() async throws {
        let h = host()
        FakeTokenProtocol.register(host: h, status: 200,
                                   body: Data(#"{"token":"","access_token":"def"}"#.utf8))
        let token = try await fetcher().fetchToken(using: spec(h))
        #expect(token == "def")
    }

    @Test("fetchToken: HTTP 401 → tokenFetchFailed с кодом")
    func fetchHTTPError() async {
        let h = host()
        FakeTokenProtocol.register(host: h, status: 401, body: Data("unauthorized".utf8))
        do {
            _ = try await fetcher().fetchToken(using: spec(h))
            Issue.record("expected tokenFetchFailed")
        } catch let error as AgentResourceInstallError {
            guard case .tokenFetchFailed(let detail) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(detail.contains("401"))
        } catch {
            Issue.record("wrong type: \(error)")
        }
    }

    @Test("fetchToken: не-JSON ответ → tokenFetchFailed")
    func fetchInvalidJSON() async {
        let h = host()
        FakeTokenProtocol.register(host: h, status: 200, body: Data("not json".utf8))
        do {
            _ = try await fetcher().fetchToken(using: spec(h))
            Issue.record("expected tokenFetchFailed")
        } catch let error as AgentResourceInstallError {
            guard case .tokenFetchFailed(let detail) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(detail.contains("Invalid token response"))
        } catch {
            Issue.record("wrong type: \(error)")
        }
    }

    @Test("fetchToken: ключ не найден → tokenFetchFailed")
    func fetchKeyNotFound() async {
        let h = host()
        FakeTokenProtocol.register(host: h, status: 200, body: Data(#"{"other":"x"}"#.utf8))
        do {
            _ = try await fetcher().fetchToken(using: spec(h, keys: ["token"]))
            Issue.record("expected tokenFetchFailed")
        } catch let error as AgentResourceInstallError {
            guard case .tokenFetchFailed(let detail) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(detail.contains("Token key not found"))
        } catch {
            Issue.record("wrong type: \(error)")
        }
    }
}
