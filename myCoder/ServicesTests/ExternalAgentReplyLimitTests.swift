import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("ACP response output limit is visible without leaking provider metadata")
struct ExternalAgentReplyLimitTests {
    enum Reasons: String, CaseIterable, Sendable {
        case length
        case maxTokens = "MAX_TOKENS"
        case maxOutputTokens = "max_output_tokens"
        case stop
        case unknown = "fixture-private-status"
        case missing

        var isLimit: Bool {
            self == .length || self == .maxTokens || self == .maxOutputTokens
        }
    }

    private final class ScriptedACP: URLProtocol {
        static let counts = Mutex<[String: Int]>([:])

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host == "acp-limit-fixture.invalid"
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let url = Self.canonicalRequest(for: request).url!
            let reason = url.pathComponents[1]
            Self.counts.withLock { $0[reason, default: 0] += 1 }
            let ending = reason == "missing" ? "" : ",\"finish_reason\":\"\(reason)\""
            let json = """
            {"id":"c1","object":"chat.completion","created":1,"model":"fixture-m","choices":[
              {"index":0,"message":{"role":"assistant","content":"Saved prefix","reasoning":"Fixture reasoning"}\(ending)}
            ],"usage":{"prompt_tokens":11,"completion_tokens":10}}
            """
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    @Test("A recognized limit preserves text, classifies the end, emits exactly one notice, and does not retry",
          arguments: Reasons.allCases)
    func bufferedReplyCarriesKnownLimit(reason: Reasons) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedACP.self]
        let client = ACPClient(baseURL: URL(string: "https://acp-limit-fixture.invalid/\(reason.rawValue)")!,
                               session: URLSession(configuration: config))
        let transport = ExternalAgentTransport {
            try await ExternalAgentReply.acp(
                client: client, messages: [], model: "fixture-m", agent: "build", variant: nil,
                parameters: .init(), providerID: "fixture-acp", retryNow: nil, onRetry: { _ in })
        }
        let stream = try await transport.stream(TurnRequest(messages: [], model: "fixture-m"))
        var events: [TransportEvent] = []
        for try await event in stream { events.append(event) }
        let usage = UsageCapture(promptTokens: 11, completionTokens: 10, modelID: "fixture-m", providerID: "fixture-acp")
        var expected: [TransportEvent] = [.text("Saved prefix"), .usage(usage)]
        if reason.isLimit { expected.append(.notice("ACP: " + L.t("cut by the output limit"))) }
        expected.append(.finish(reason: reason.isLimit ? "length" : "stop"))
        #expect(events == expected)
        #expect(ScriptedACP.counts.withLock { $0[reason.rawValue] } == 1)
    }
}
