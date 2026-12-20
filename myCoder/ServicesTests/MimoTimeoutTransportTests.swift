import Foundation
import Testing
import MyCoderCore
import MyCoderServices

@Suite("MiMo timeouts are applied to the actual HTTP requests")
struct MimoTimeoutTransportTests {
    @Test("A model POST uses the long session and health uses the fast session")
    func requestsUseDifferentSessions() async throws {
        let client = MimoServeClient(host: "timeout-fixture.invalid", port: 8765, requestTimeout: 7,
                                    sessionFactory: { config in
            if config.timeoutIntervalForRequest == ChatNetworkTimeouts.noTimeout {
                #expect(config.timeoutIntervalForResource == ChatNetworkTimeouts.noTimeout)
                config.protocolClasses = [ModelAnswerProtocol.self]
            } else {
                #expect(config.timeoutIntervalForRequest == 7)
                #expect(config.timeoutIntervalForResource == 12)
                config.protocolClasses = [HealthProtocol.self]
            }
            return URLSession(configuration: config)
        })
        #expect(client.modelTurnTimeout == ChatNetworkTimeouts.noTimeout)

        let parts: [MessageContentPart] = [.text("отдельный запрос")]
        let messages = try await client.sendMessage(sessionID: "fixture", parts: parts,
                                                    options: MessageSendOptions(agent: "build"))
        #expect(messages.compactMap { $0.info?.id } == ["model-session"])
        let health = try await client.health()
        #expect(health.healthy)
        #expect(health.version == "fast-session")
    }

    @MainActor
    @Test("The SSE connection uses the long session and delivers the fixture event")
    func sseConnectsWithLongTimeouts() async throws {
        let client = SSEClient(sessionFactory: { config in
            #expect(config.timeoutIntervalForRequest == ChatNetworkTimeouts.noTimeout)
            #expect(config.timeoutIntervalForResource == ChatNetworkTimeouts.noTimeout)
            config.protocolClasses = [EventProtocol.self]
            return URLSession(configuration: config)
        })
        var events: [String] = []
        client.onEvent = { type, payload in
            if let id = payload["id"]?.stringValue {
                events.append("\(type):\(id)")
            }
        }
        defer { client.disconnect() }
        let url = try #require(URL(string: "http://timeout-fixture.invalid/event"))
        client.connect(url: url)
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while events.isEmpty && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(events == ["session.idle:fixture"])
    }
}

/// Both fixtures consume every request of their separate session; an unexpected
/// route fails immediately and cannot fall through to a real network request.
private class TimeoutFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    /// - Input: expected JSON, or nil for a route/session mismatch.
    /// - Output: one synthetic HTTP response.
    /// - What: fail an unexpected request without leaving the process.
    /// - Dependencies: `URLProtocolClient`.
    func finish(with body: String?) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: body == nil ? 422 : 200,
                                             httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class EventProtocol: TimeoutFixtureProtocol {
    override func startLoading() {
        let valid = request.httpMethod == "GET" && request.url?.path == "/event"
            && request.value(forHTTPHeaderField: "Accept") == "text/event-stream"
        finish(with: valid ? #"data: {"payload":{"type":"session.idle","id":"fixture"}}"# + "\n\n" : nil)
    }
}

private final class ModelAnswerProtocol: TimeoutFixtureProtocol {
    override func startLoading() {
        let valid = request.httpMethod == "POST" && request.url?.path == "/session/fixture/message"
            && request.timeoutInterval != 600
        finish(with: valid ? #"{"info":{"id":"model-session","role":"assistant"},"parts":[]}"# : nil)
    }
}

private final class HealthProtocol: TimeoutFixtureProtocol {
    override func startLoading() {
        let valid = request.httpMethod == "GET" && request.url?.path == "/global/health"
        finish(with: valid ? #"{"healthy":true,"version":"fast-session"}"# : nil)
    }
}
