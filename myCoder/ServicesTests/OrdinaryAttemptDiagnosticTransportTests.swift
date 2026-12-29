import Foundation
import Synchronization
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
@Suite("Ordinary attempt diagnostics from dispatched requests")
struct OrdinaryAttemptDiagnosticTransportTests {
    private let history = [
        DirectChatMessage(role: "system", content: "SYSTEM_SECRET_é"),
        DirectChatMessage(role: "user", content: "PROMPT_SECRET_/fake/path")
    ]
    private let providerKey = "SYNTHETIC_API_KEY_oag07"
    private enum UnexpectedDispatch: Error { case denied }

    private enum Script: Sendable {
        case http(Int, String, retryAfter: String? = nil)
        case failure(URLError.Code)
        static func sse(_ body: String) -> Self { .http(200, body) }
    }

    private struct Fixture: Sendable {
        var scripts: [Script]
        var bodies: [Data] = []
    }

    // A separate URLProtocol per synthetic host. No callback is made under a
    // mutex and no request can run outside this ephemeral session.
    private final class WireProtocol: URLProtocol {
        private static let fixtures = Mutex<[String: Fixture]>([:])

        static func register(_ host: String, _ script: [Script]) {
            fixtures.withLock { $0[host] = Fixture(scripts: script) }
        }

        static func captured(_ host: String) -> [Data] {
            fixtures.withLock { $0[host]?.bodies ?? [] }
        }

        static func remove(_ host: String) {
            fixtures.withLock { _ = $0.removeValue(forKey: host) }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".oag07.mycoder.test") == true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        private static func bodyData(_ request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer { buffer.deallocate() }
            while stream.hasBytesAvailable {
                let read = stream.read(buffer, maxLength: 4096)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }

        override func startLoading() {
            guard let url = request.url, let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            let body = Self.bodyData(request)
            let script: Script? = Self.fixtures.withLock { fixtures in
                guard var fixture = fixtures[host] else { return nil }
                fixture.bodies.append(body)
                let next = fixture.scripts.isEmpty ? nil : fixture.scripts.removeFirst()
                fixtures[host] = fixture
                return next
            }
            guard let script else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            switch script {
            case .failure(let code):
                client?.urlProtocol(self, didFailWithError: URLError(code))
            case .http(let status, let text, let retryAfter):
                var fields = ["Content-Type": status == 200 ? "text/event-stream" : "text/plain"]
                if let retryAfter { fields["Retry-After"] = retryAfter }
                guard let response = HTTPURLResponse(url: url, statusCode: status,
                                                     httpVersion: "HTTP/1.1", headerFields: fields) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(text.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
        }

        override func stopLoading() {}
    }

    // The existing URLSession completion transport can select shared proxies;
    // use its real injectable DirectChatTransport boundary instead.
    private final class CompletionFixture: DirectChatTransport, Sendable {
        private let response: (Int, Data)?
        let bodies = SendableBox<[Data]>([])

        init(_ response: (Int, Data)?) { self.response = response }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            bodies.mutate { $0.append(body) }
            return response
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    private struct Receipt {
        let error: Error?
        let response: DirectChatResult?
        let bodies: [Data]
        let lines: [String]
        let attempts: [RecordedAPIAttempt]
        let dispatches: Int

        var fields: [[String: String]] {
            lines.filter { $0.hasPrefix("[ATTEMPT] ") }.map { line in
                var fields = [String: String]()
                for field in String(line.dropFirst(10)).components(separatedBy: " · ") {
                    let pair = field.split(separator: "=", maxSplits: 1)
                    if pair.count == 2 { fields[String(pair[0])] = String(pair[1]) }
                }
                return fields
            }
        }
    }

    private func preparation() throws -> (Message, DirectAttemptUsageRecorder) {
        let prep = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: .now))
        let message = Message(id: "reply", role: .assistant, content: "", isFinished: false,
                              recordedLocalPreparationAttempts: RecordedLocalPreparationAttempts([prep]))
        let recorder = try #require(DirectAttemptUsageRecorder(sessionID: "test-chat", assistantID: "reply",
                                                               messages: [message]))
        return (message, recorder)
    }

    private func stream(_ scripts: [Script], maxTokens: Int? = 64, authorized: Bool = true) async throws -> Receipt {
        let host = UUID().uuidString.lowercased() + ".oag07.mycoder.test"
        let defaults = TestDefaults("oag07-private-stream")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WireProtocol.self]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        WireProtocol.register(host, scripts)
        defer {
            session.invalidateAndCancel()
            WireProtocol.remove(host)
            defaults.removeDomain()
        }
        let (message, recorder) = try preparation()
        var row = message
        let lines = SendableBox<[String]>([])
        let dispatches = SendableBox(0)
        let count = scripts.count
        let pauses = SendableBox(0)
        let sink = StreamDiagnostics.Sink(isEnabled: { true }, log: { line in
            lines.mutate { $0.append(line) }
        })
        let response: DirectChatResult?
        let error: Error?
        do {
            response = try await DirectChatStreamer.stream(
                baseURL: "http://\(host)/v1", apiKey: providerKey, model: "SYNTHETIC_MODEL",
                messages: history, parameters: ModelCallParameters(maxTokens: maxTokens), timeout: 5,
                maxContinuations: 2, requireValidToolStream: true, retrySleep: { _ in
                    pauses.mutate { $0 += 1 }
                    if pauses.value > 16 { throw UnexpectedDispatch.denied }
                },
                quotaGate: nil, quotaProviders: [], quotaDefaults: defaults, session: session,
                authorizeDispatch: {
                    guard authorized, dispatches.value < count else { throw UnexpectedDispatch.denied }
                }, usageRecorder: recorder, onDispatchStarted: { dispatches.mutate { $0 += 1 } },
                diagnostics: sink, onUpdate: { _ in })
            error = nil
        } catch let failure {
            response = nil
            error = failure
        }
        recorder.commit(into: &row, sessionID: "test-chat")
        let attempts = row.recordedLocalPreparationAttempts?.observations.first?.apiAttempts ?? []
        return Receipt(error: error, response: response, bodies: WireProtocol.captured(host), lines: lines.value,
                       attempts: attempts, dispatches: dispatches.value)
    }

    private func completion(_ planned: (Int, Data)?, maxTokens: Int? = 64) async throws -> Receipt {
        let defaults = TestDefaults("oag07-private-completion")
        defer { defaults.removeDomain() }
        var (row, recorder) = try preparation()
        let fixture = CompletionFixture(planned)
        let lines = SendableBox<[String]>([])
        let dispatches = SendableBox(0)
        let sink = StreamDiagnostics.Sink(isEnabled: { true }, log: { line in
            lines.mutate { $0.append(line) }
        })
        let response: DirectChatResult?
        let error: Error?
        do {
            response = try await DirectChatClient.send(
                baseURL: "https://not-a-network-call.oag07.mycoder.test/private", apiKey: providerKey,
                model: "SYNTHETIC_MODEL", messages: history,
                parameters: ModelCallParameters(maxTokens: maxTokens), transport: fixture,
                quotaGate: nil, quotaProviders: [], quotaDefaults: defaults, usageRecorder: recorder,
                diagnostics: sink, onDispatchStarted: { dispatches.mutate { $0 += 1 } })
            error = nil
        } catch let failure {
            response = nil
            error = failure
        }
        recorder.commit(into: &row, sessionID: "test-chat")
        let attempts = row.recordedLocalPreparationAttempts?.observations.first?.apiAttempts ?? []
        return Receipt(error: error, response: response, bodies: fixture.bodies.value, lines: lines.value,
                       attempts: attempts, dispatches: dispatches.value)
    }

    private func assertActualRequests(_ receipt: Receipt, transport: String) throws {
        let fields = receipt.fields
        #expect(fields.count == receipt.bodies.count)
        #expect(fields.count == receipt.attempts.count)
        #expect(fields.count == receipt.dispatches)
        guard fields.count == receipt.bodies.count, fields.count == receipt.attempts.count else { return }
        for (index, entry) in fields.enumerated() {
            let body = receipt.bodies[index]
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(entry["wire_body_bytes"] == String(body.count))
            #expect(entry["sent_max_output_tokens"] == ((json["max_tokens"] as? Int).map(String.init) ?? "not_reported"))
            #expect(entry["system_instruction_bytes"] == String(history[0].content.utf8.count))
            #expect(entry["attempt_id"] == receipt.attempts[index].id.uuidString.lowercased())
            #expect(entry["transport"] == transport)
            #expect(entry["context_limit"] == "not_reported")
            #expect(entry["output_limit"] == "not_reported")
        }
        #expect(Set(fields.compactMap { $0["attempt_id"] }).count == fields.count)
        let typedLines = receipt.lines.filter { $0.hasPrefix("[ATTEMPT] ") }.joined(separator: "\n")
        for forbidden in ["SYSTEM_SECRET", "PROMPT_SECRET", "API_KEY", "SYNTHETIC_MODEL", "/fake/path",
                          "oag07.mycoder.test", "First. ", "MORE_SECRET", "Loading model", "context exceeded"] {
            #expect(!typedLines.contains(forbidden))
        }
    }

    @Test("Physical length continuation uses observed finish and independent partial usage, never inherited counts")
    func confirmedTail() async throws {
        let first = #"data: {"choices":[{"delta":{"content":"First. "},"finish_reason":"length"}],"usage":{"prompt_tokens":0,"completion_tokens":12}}"#
        let last = #"data: {"choices":[{"delta":{"content":"Second."},"finish_reason":"stop"}],"usage":{"completion_tokens":7}}"#
        let receipt = try await stream([.sse(first + "\n\n"), .sse(last + "\n\ndata: [DONE]\n\n")])
        #expect(receipt.error == nil)
        #expect(receipt.response?.content == "First. Second.")
        try assertActualRequests(receipt, transport: "stream")
        let a = try #require(receipt.fields.first)
        let b = try #require(receipt.fields.dropFirst().first)
        #expect(a["http_status"] == "200")
        #expect(a["terminal"] == "response")
        #expect(a["finish_reason"] == "length")
        #expect(a["done_marker"] == "not_observed")
        #expect(a["provider_prompt_tokens"] == "0")
        #expect(a["provider_completion_tokens"] == "12")
        #expect(a["output_limit_reported"] == "yes")
        #expect(a["dispatch_reason"] == "not_reported")
        #expect(b["dispatch_reason"] == "reported_output_limit_tail")
        #expect(b["finish_reason"] == "stop")
        #expect(b["done_marker"] == "observed")
        #expect(b["output_limit_reported"] == "no")
        #expect(b["provider_prompt_tokens"] == "not_reported")
        #expect(b["provider_completion_tokens"] == "7")
        #expect(receipt.bodies.count == 2)
    }

    @Test("Actual HTTP 503 only classifies an exact loading body, before Retry-After decoration",
          arguments: ["Loading model", "MORE_SECRET Loading model context exceeded"])
    func httpCause(_ body: String) async throws {
        let receipt = try await stream([.http(503, body, retryAfter: "2")], maxTokens: nil)
        #expect(receipt.error != nil)
        try assertActualRequests(receipt, transport: "stream")
        let entry = try #require(receipt.fields.first)
        #expect(receipt.fields.count == 1)
        #expect(entry["terminal"] == "failed")
        #expect(entry["http_status"] == "503")
        #expect(entry["retry_reason"] == (body == "Loading model" ? "model_loading" : "http_error"))
        #expect(entry["sent_max_output_tokens"] == "not_reported")
        #expect(entry["provider_prompt_tokens"] == "not_reported")
        #expect(entry["output_limit_reported"] == "no")
        #expect(entry["dispatch_reason"] == "not_reported")
    }

    @Test("Actual connection failure has a typed cause and no invented HTTP response")
    func connection() async throws {
        let receipt = try await stream([.failure(.cannotConnectToHost)])
        #expect(receipt.error != nil)
        try assertActualRequests(receipt, transport: "stream")
        let entry = try #require(receipt.fields.first)
        #expect(receipt.fields.count == 1)
        #expect(entry["terminal"] == "failed")
        #expect(entry["retry_reason"] == "connection")
        #expect(entry["http_status"] == "not_reported")
    }

    @Test("Empty EOF reconnects exact request; partial EOF does not claim retry or terminal")
    func eof() async throws {
        let role = #"data: {"choices":[{"delta":{"role":"assistant"}}]}"#
        let response = #"data: {"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}]}"#
        let empty = try await stream([.sse(role + "\n\n"), .sse(response + "\n\ndata: [DONE]\n\n")])
        #expect(empty.error == nil)
        try assertActualRequests(empty, transport: "stream")
        let a = try #require(empty.fields.first)
        let b = try #require(empty.fields.dropFirst().first)
        #expect(a["terminal"] == "interrupted")
        #expect(a["retry_reason"] == "unexpected_eof")
        #expect(b["dispatch_reason"] == "unexpected_eof")
        #expect(b["terminal"] == "response")
        let firstBody = try #require(empty.bodies.first)
        let lastBody = try #require(empty.bodies.last)
        #expect(try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: firstBody),
                                           options: .sortedKeys)
             == JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: lastBody),
                                       options: .sortedKeys))

        let partialFrame = #"data: {"choices":[{"delta":{"content":"First. "}}]}"#
        let partial = try await stream([.sse(partialFrame + "\n\n")])
        #expect(partial.error is DirectStreamPartialReplyInterrupted)
        try assertActualRequests(partial, transport: "stream")
        let p = try #require(partial.fields.first)
        #expect(partial.fields.count == 1)
        #expect(p["terminal"] == "interrupted")
        #expect(p["retry_reason"] == "unexpected_eof")
        #expect(p["dispatch_reason"] == "not_reported")
        #expect(p["done_marker"] == "not_observed")
    }

    @Test("Completion reports invalid or absent usage as unknown and never invents transport codes")
    func completionEvidence() async throws {
        let body = #"{"choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":true,"completion_tokens":1.5}}"#
        let receipt = try await completion((200, Data(body.utf8)))
        #expect(receipt.error == nil)
        try assertActualRequests(receipt, transport: "completion")
        let entry = try #require(receipt.fields.first)
        #expect(entry["terminal"] == "response")
        #expect(entry["http_status"] == "200")
        #expect(entry["finish_reason"] == "stop")
        #expect(entry["done_marker"] == "not_observed")
        #expect(entry["provider_prompt_tokens"] == "not_reported")
        #expect(entry["provider_completion_tokens"] == "not_reported")

        let missing = try await completion(nil, maxTokens: nil)
        #expect(missing.error != nil)
        try assertActualRequests(missing, transport: "completion")
        let m = try #require(missing.fields.first)
        #expect(m["terminal"] == "failed")
        #expect(m["retry_reason"] == "transport_other")
        #expect(m["http_status"] == "not_reported")
    }

    @Test("A decoded completion with no content is a decode failure; explicit blank text is empty",
          arguments: ["{}", #"{"usage":{"prompt_tokens":12}}"#, #"{"choices":[{"message":{"content":"  "}}]}"#])
    func unusableCompletionMatchesActualFailure(_ body: String) async throws {
        let receipt = try await completion((200, Data(body.utf8)))
        try assertActualRequests(receipt, transport: "completion")
        let fields = try #require(receipt.fields.first)
        let blank = body.contains(#""content""#)
        #expect(receipt.error as? DirectChatError == (blank ? .emptyResponse : .decode))
        #expect(fields["terminal"] == "failed")
        #expect(fields["retry_reason"] == (blank ? "empty_response" : "decode_failed"))
        #expect(fields["http_status"] == "200")
        #expect(fields["provider_prompt_tokens"] == (body.contains(#""usage""#) ? "12" : "not_reported"))
        #expect(fields["provider_completion_tokens"] == "not_reported")
    }

    @Test("Latest physical SSE usage is one report, not a sum or inherited partial report")
    func incompleteUsageReport() async throws {
        let first = #"data: {"choices":[{"delta":{"content":"ok"}}],"usage":{"prompt_tokens":120,"completion_tokens":4}}"#
        let last = #"data: {"choices":[{"delta":{},"finish_reason":"stop"}],"usage":{"completion_tokens":0}}"#
        let receipt = try await stream([.sse(first + "\n\n" + last + "\n\ndata: [DONE]\n\n")])
        #expect(receipt.error == nil)
        try assertActualRequests(receipt, transport: "stream")
        let entry = try #require(receipt.fields.first)
        #expect(entry["provider_prompt_tokens"] == "not_reported")
        #expect(entry["provider_completion_tokens"] == "0")
    }

    @Test("Rejected dispatch has no physical attempt or wire request")
    func blockedDispatch() async throws {
        let receipt = try await stream([.sse("data: [DONE]\n\n")], authorized: false)
        #expect(receipt.error is UnexpectedDispatch)
        try assertActualRequests(receipt, transport: "stream")
        #expect(receipt.fields.isEmpty)
        #expect(receipt.bodies.isEmpty)
        #expect(receipt.attempts.isEmpty)
    }
}
