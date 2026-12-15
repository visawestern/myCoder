import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Transport-ветви `MimoServeClient` через инъецированную `URLSession`
/// (URLProtocol-фейк, без сети): HTTP-ошибки, decode и connection-failure.
/// Сценарий в уникальном хосте — parallel suite'ы не перезаписывают состояние.
@Suite("MimoServeClient — transport (URLSession DI)")
struct MimoServeClientTransportTests {

    private struct Scenario {
        let status: Int
        let body: Data
    }

    private final class FakeMimoProtocol: URLProtocol {
        private static let lock = NSLock()
        private static var scenarios: [String: Scenario] = [:]

        static func register(host: String, status: Int, body: Data) {
            lock.lock()
            scenarios[host] = Scenario(status: status, body: body)
            lock.unlock()
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".mimo.test") == true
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

    private func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeMimoProtocol.self]
        return URLSession(configuration: config)
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).mimo.test"
    }

    private func client(_ h: String) -> MimoServeClient {
        MimoServeClient(host: h, port: 8765, session: session())
    }

    @Test("health: 200 + JSON — реальный decode")
    func healthDecodes() async throws {
        let h = host()
        FakeMimoProtocol.register(host: h, status: 200,
                                  body: Data(#"{"healthy":true,"version":"1.2"}"#.utf8))
        let response = try await client(h).health()
        #expect(response.healthy == true)
        #expect(response.version == "1.2")
    }

    @Test("health: HTTP 500 → httpError(statusCode: 500)")
    func healthHTTPError() async {
        let h = host()
        FakeMimoProtocol.register(host: h, status: 500, body: Data("boom".utf8))
        do {
            _ = try await client(h).health()
            Issue.record("ожидалась HTTP-ошибка")
        } catch let error as MimoServeError {
            guard case .httpError(let code, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 500)
        } catch {
            Issue.record("неверный тип ошибки: \(error)")
        }
    }

    @Test("sessions: битый JSON → ошибка decode")
    func sessionsDecodeError() async {
        let h = host()
        FakeMimoProtocol.register(host: h, status: 200, body: Data("not json".utf8))
        do {
            _ = try await client(h).sessions()
            Issue.record("ожидалась ошибка decode")
        } catch is DecodingError {
            // get() бросает сырой DecodingError из JSONDecoder — это честный отказ.
        } catch {
            Issue.record("неверный тип ошибки: \(error)")
        }
    }

    @Test("post: HTTP 404 → httpError ( план LINES POST ветви )")
    func postHTTPError() async {
        let h = host()
        FakeMimoProtocol.register(host: h, status: 404, body: Data("nope".utf8))
        do {
            _ = try await client(h).abortSession(id: "s1")
            Issue.record("ожидалась HTTP-ошибка")
        } catch let error as MimoServeError {
            guard case .httpError(let code, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 404)
        } catch {
            Issue.record("неверный тип ошибки: \(error)")
        }
    }
}
