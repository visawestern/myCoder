import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

/// One MiMo HTTP reply bound to an ephemeral session and a unique synthetic host.
struct MimoServeURLFixture: Sendable {
    struct RequestReceipt: Equatable, Sendable {
        let method: String
        let path: String
    }

    private let host: String
    private let session: URLSession

    init(status: Int, body: Data) {
        host = "\(UUID().uuidString.lowercased()).mimo.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        session = URLSession(configuration: configuration)
        FixtureProtocol.register(host: host, status: status, body: body)
    }

    var client: MimoServeClient { MimoServeClient(host: host, port: 8765, session: session) }

    var requests: [RequestReceipt] { FixtureProtocol.requests(for: host) }

    func close() {
        session.invalidateAndCancel()
        FixtureProtocol.remove(host: host)
    }

    private final class FixtureProtocol: URLProtocol {
        private struct Scenario {
            let status: Int
            let body: Data
            var requests: [RequestReceipt] = []
        }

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

        // Only installed on fixture-owned sessions. Catch malformed fixture routes too.
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let receipt = RequestReceipt(method: request.httpMethod ?? "", path: url.path)
            let scenario = Self.scenarios.withLock { scenarios in
                scenarios[host]?.requests.append(receipt)
                return scenarios[host]
            }
            // URLProtocolClient callbacks are not called while holding the scenario lock.
            guard let scenario, let response = HTTPURLResponse(
                url: url, statusCode: scenario.status, httpVersion: "HTTP/1.1", headerFields: nil
            ) else {
                Issue.record("MiMo request did not match a valid fixture")
                client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: scenario.body)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}
