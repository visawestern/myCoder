import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Транспортные ветви `LiveMCPTokenFetcher` через инъецированную `URLSession`
/// (URLProtocol-фейк, без сети). Уникальный хост на сценарий — parallel suite'ы
/// не перезаписывают состояние.
@Suite("MCP token fetcher — транспортные ветви")
struct MCPTokenFetcherTransportTests {

    private struct RequestReceipt: Equatable, Sendable {
        let method: String
        let path: String
        let contentType: String?
    }

    private struct Scenario {
        let status: Int
        let body: Data
        var requests: [RequestReceipt] = []
    }

    private final class FakeTokenProtocol: URLProtocol {
        private static let scenarios = Mutex<[String: Scenario]>([:])

        static func register(host: String, status: Int, body: Data) {
            scenarios.withLock { $0[host] = Scenario(status: status, body: body) }
        }

        static func remove(host: String) {
            _ = scenarios.withLock { $0.removeValue(forKey: host) }
        }

        static func requests(for host: String) -> [RequestReceipt] {
            scenarios.withLock { $0[host]?.requests ?? [] }
        }

        // Installed only on a test session. Unregistered hosts must not fall through to a real request.
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let receipt = RequestReceipt(
                method: request.httpMethod ?? "",
                path: url.path,
                contentType: request.value(forHTTPHeaderField: "Content-Type")
            )
            let scenario = Self.scenarios.withLock { scenarios in
                scenarios[host]?.requests.append(receipt)
                return scenarios[host]
            }
            // The URLProtocol client is invoked after releasing the fixture lock.
            guard let scenario, let response = HTTPURLResponse(
                url: url, statusCode: scenario.status, httpVersion: "HTTP/1.1", headerFields: nil
            ) else {
                Issue.record("Token fetch did not match a registered fixture")
                client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: scenario.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private struct Fixture: Sendable {
        private let host: String
        private let session: URLSession

        init(status: Int, body: Data) {
            host = "\(UUID().uuidString.lowercased()).token.invalid"
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [FakeTokenProtocol.self]
            session = URLSession(configuration: configuration)
            FakeTokenProtocol.register(host: host, status: status, body: body)
        }

        func fetch(keys: [String] = ["token", "access_token"]) async throws -> String? {
            let spec = CatalogMCPTokenSpec(url: "https://\(host)/token", method: "post",
                                          body: #"{"grant":"client_credentials"}"#, tokenKeys: keys)
            return try await LiveMCPTokenFetcher(session: session).fetchToken(using: spec)
        }

        var requests: [RequestReceipt] { FakeTokenProtocol.requests(for: host) }

        func close() {
            session.invalidateAndCancel()
            FakeTokenProtocol.remove(host: host)
        }
    }

    @Test("fetchToken: 200 + JSON — первый непустой ключ")
    func fetchSuccess() async throws {
        let fixture = Fixture(status: 200, body: Data(#"{"token":"abc","access_token":"def"}"#.utf8))
        defer { fixture.close() }
        let token = try await fixture.fetch()
        #expect(token == "abc")
    }

    @Test("fetchToken: 200 + пустое значение ключа → следующий ключ")
    func fetchEmptyKeyFallsThrough() async throws {
        let fixture = Fixture(status: 200, body: Data(#"{"token":"","access_token":"def"}"#.utf8))
        defer { fixture.close() }
        let token = try await fixture.fetch()
        #expect(token == "def")
    }

    @Test("fetchToken: HTTP 401 → tokenFetchFailed с кодом")
    func fetchHTTPError() async {
        let fixture = Fixture(status: 401, body: Data("unauthorized".utf8))
        defer { fixture.close() }
        do {
            _ = try await fixture.fetch()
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
        let fixture = Fixture(status: 200, body: Data("not json".utf8))
        defer { fixture.close() }
        do {
            _ = try await fixture.fetch()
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
        let fixture = Fixture(status: 200, body: Data(#"{"other":"x"}"#.utf8))
        defer { fixture.close() }
        do {
            _ = try await fixture.fetch(keys: ["token"])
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

    @Test("Parallel sessions receive only their own synthetic result and POST receipt")
    func parallelTokenFixturesStayIndependent() async throws {
        let one = Fixture(status: 200, body: Data(#"{"token":"test-fixture-a"}"#.utf8))
        let two = Fixture(status: 200, body: Data(#"{"access_token":"test-fixture-b"}"#.utf8))
        defer {
            one.close()
            two.close()
        }

        async let first = one.fetch()
        async let second = two.fetch()
        let result = try await (first, second)

        #expect(result.0 == "test-fixture-a")
        #expect(result.1 == "test-fixture-b")
        let request = RequestReceipt(method: "POST", path: "/token", contentType: "application/json")
        #expect(one.requests == [request])
        #expect(two.requests == [request])
    }
}
