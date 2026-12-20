import Foundation
import Synchronization
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Configured provider probe reports transport metadata only")
struct ProviderToolSupportDiagnosticTests {
    enum Scenario: String, CaseIterable, Sendable {
        case timeout, cancelled, supported, rejected, unauthenticated
        case genericFailure = "generic"

        var result: Bool? {
            switch self {
            case .supported: true
            case .rejected: false
            default: nil
            }
        }

        var failure: String? {
            switch self {
            case .timeout: "networkCode(-1001)"
            case .cancelled: "networkCode(-999)"
            case .genericFailure: "requestFailed"
            default: nil
            }
        }
    }

    private final class FixtureProtocol: URLProtocol, @unchecked Sendable {
        // The fixture uses a non-network scheme and never falls through to HTTP.
        override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "fixture-probe" }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            guard let url = request.url, let host = url.host, let scenario = Scenario(rawValue: host),
                  request.httpMethod == "POST", request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-header",
                  request.value(forHTTPHeaderField: "Content-Type") == "application/json" else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let info: [String: Any] = [
                NSLocalizedDescriptionKey: "fixture-unwrapped-detail",
                NSURLErrorFailingURLErrorKey: url
            ]
            switch scenario {
            case .timeout, .cancelled:
                let code: URLError.Code = scenario == .timeout ? .timedOut : .cancelled
                client?.urlProtocol(self, didFailWithError: URLError(code, userInfo: info))
            case .genericFailure:
                client?.urlProtocol(self, didFailWithError: NSError(domain: "fixture-underlying", code: 51, userInfo: info))
            case .supported:
                reply(200, body: #"{"choices":[{"message":{"tool_calls":[{"function":{"name":"list_dir","arguments":"{}"}}]}}]}"#, url: url)
            case .rejected:
                reply(400, body: "tools are unsupported", url: url)
            case .unauthenticated:
                reply(401, body: "unauthenticated", url: url)
            }
        }

        private func reply(_ code: Int, body: String, url: URL) {
            guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    @Test("Normal and failed probe outcomes; no URL or underlying error text in diagnostics",
          arguments: Scenario.allCases)
    func logsAreMetadataOnly(scenario: Scenario) async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let address = "fixture-probe://fixture-user:fixture-pass@\(scenario.rawValue)/fixture-path?fixture=fixture-query"
        let records = Mutex<[String]>([])
        let result = await AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            await ProviderToolSupportProbe.probe(baseURL: address, apiKey: "fixture-header", model: "fixture-model", session: session)
        }
        #expect(result == scenario.result)
        let captured = records.withLock { $0 }
        let expected = scenario.failure.map { ["⚠️ Tool-support probe request failed: \($0)"] } ?? []
        let metadataOnly = captured == expected
        #expect(metadataOnly)
        let exposedSource = captured.map { SecretRedactor.redact($0) }.contains {
            ["fixture-user", "fixture-pass", "fixture-path", "fixture-query",
             "fixture-unwrapped-detail", "fixture-underlying", "fixture-header"].contains(where: $0.contains)
        }
        #expect(!exposedSource)
    }
}
