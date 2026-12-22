import Synchronization
import Foundation
import Testing
@testable import MyCoderCore

/// Транспортные ветви `URLSessionProviderProbe` через инъецированную
/// `URLSession` (URLProtocol-фейк, без сети). Уникальный хост на сценарий —
/// parallel suite'ы не перезаписывают общее состояние.
@Suite("Provider probe — транспорт (URLSession DI)")
struct URLSessionProviderProbeTests {

    private struct Scenario {
        let status: Int
        let body: Data
    }

    private final class FakeProbeProtocol: URLProtocol {
        private struct State {
            var scenarios: [String: Scenario] = [:]
            var seenHeaders: [String: [String: String]] = [:]
        }
        private static let state = Mutex(State())

        static func register(host: String, status: Int, body: Data) {
            state.withLock { $0.scenarios[host] = Scenario(status: status, body: body) }
        }

        static func headers(for host: String) -> [String: String]? {
            state.withLock { $0.seenHeaders[host] }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".probe.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            let headers = request.allHTTPHeaderFields ?? [:]
            let scenario = Self.state.withLock { state in
                state.seenHeaders[host] = headers
                return state.scenarios[host]
            }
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
        config.protocolClasses = [FakeProbeProtocol.self]
        return URLSession(configuration: config)
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).probe.test"
    }

    @Test("get: валидный URL → статус и данные, заголовки доходят")
    func getSuccessWithHeaders() async {
        let h = host()
        FakeProbeProtocol.register(host: h, status: 200, body: Data(#"{"ok":true}"#.utf8))
        let probe = URLSessionProviderProbe(session: session())
        let result = await probe.get(url: "http://\(h)/v1/models",
                                     headers: ["Authorization": "Bearer tok"])
        #expect(result?.0 == 200)
        #expect(result?.1 == Data(#"{"ok":true}"#.utf8))
        #expect(FakeProbeProtocol.headers(for: h)?["Authorization"] == "Bearer tok")
    }

    @Test("get: невалидный URL → nil")
    func getInvalidURL() async {
        let probe = URLSessionProviderProbe(session: session())
        let result = await probe.get(url: "://not a url", headers: [:])
        #expect(result == nil)
    }

    /// `overallTimeout: 60` — load-proof харнесс (прогон 2026-12-09: под
    /// нагрузкой URLSession-делегаты не успевали за дефолтные 10с). Политика
    /// дефолтного таймаута проверяется в E23E24-тестах.
    @Test("detect: реальный URLSessionProviderProbe + фейк → STRATA")
    func detectWithLiveProbe() async {
        let h = host()
        FakeProbeProtocol.register(host: h, status: 200,
                                   body: Data(#"{"data":[{"id":"strata-model"}]}"#.utf8))
        let probe = URLSessionProviderProbe(session: session())
        let info = await ProviderAutoDetector.detect(host: h, port: 8399, probe: probe, overallTimeout: 60)
        #expect(info?.kind == .strata)
        #expect(info?.models == ["strata-model"])
        #expect(info?.baseURL == "http://\(h):8399")
    }
}
