import Foundation
import Synchronization
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

/// These tests exercise URLSession.bytes + the real DirectChatClient completion
/// POST boundary. They use only synthetic hosts, explicit fixture defaults,
/// injected diagnostics and an isolated completion transport; no live provider.
@MainActor
@Suite("Actual ordinary compaction transport")
struct OrdinaryActualCompactionTransportTests {
    private static let contextError = #"{"error":{"code":"context_length_exceeded","type":"invalid_request_error","param":"messages","message":"synthetic"}}"#
    private static let tailSSE = #"data: {"choices":[{"delta":{"content":"actual output tail"},"finish_reason":"length"}]}"# + "\n\ndata: [DONE]\n\n"
    private static let cleanSSE = #"data: {"choices":[{"delta":{"content":"done"},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"

    struct Response: Sendable {
        let status: Int
        let text: String
        let retryAfter: String?
        init(_ status: Int, _ text: String, retryAfter: String? = nil) {
            self.status = status
            self.text = text
            self.retryAfter = retryAfter
        }
    }
    private struct Fixture: Sendable {
        var script: [Response]
        var bodies: [Data] = []
    }
    private final class Wire: URLProtocol {
        private static let fixtures = Mutex<[String: Fixture]>([:])
        static func setup(_ host: String, _ script: [Response]) { fixtures.withLock { $0[host] = Fixture(script: script) } }
        static func bodies(_ host: String) -> [Data] { fixtures.withLock { $0[host]?.bodies ?? [] } }
        static func cleanup(_ host: String) { fixtures.withLock { _ = $0.removeValue(forKey: host) } }
        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".ordinary-h06.mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        private func body() -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            let capacity = 4096
            var buffer = [UInt8](repeating: 0, count: capacity)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: capacity)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            return data
        }
        override func startLoading() {
            guard let url = request.url, let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            let bytes = body()
            let next = Self.fixtures.withLock { rows -> Response? in
                guard var fixture = rows[host] else { return nil }
                fixture.bodies.append(bytes)
                let next = fixture.script.isEmpty ? nil : fixture.script.removeFirst()
                rows[host] = fixture
                return next
            }
            guard let next else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            var fields = ["Content-Type": next.status == 200 ? "text/event-stream" : "application/json"]
            if let retry = next.retryAfter { fields["Retry-After"] = retry }
            guard let response = HTTPURLResponse(url: url, statusCode: next.status,
                httpVersion: "HTTP/1.1", headerFields: fields) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(next.text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private final class SummaryTransport: DirectChatTransport, Sendable {
        let bodies = SendableBox<[Data]>([])
        let URLs = SendableBox<[String]>([])
        let allowed: SendableBox<Bool>
        let invalidate: Bool
        private let responses: SendableBox<[Response]>
        init(allowed: SendableBox<Bool>, invalidate: Bool, responses: [Response]) {
            self.allowed = allowed
            self.invalidate = invalidate
            self.responses = SendableBox(responses)
        }
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            URLs.mutate { $0.append(url) }
            bodies.mutate { $0.append(body) }
            if invalidate { allowed.mutate { $0 = false } }
            var next: Response?
            responses.mutate { if !$0.isEmpty { next = $0.removeFirst() } }
            if let next { return (next.status, Data(next.text.utf8)) }
            return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"old task completed"},"finish_reason":"stop"}]}"#.utf8))
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    private struct Run {
        let streamBodies: [Data]
        let attemptLines: [String]
        let summaryBodies: [Data]
        let summaryURLs: [String]
        let expectedBase: String
        let error: Error?
        let results: [DirectChatResult]
        let messages: [DirectChatMessage]
        let parameters: ModelCallParameters
    }
    private func perform(_ script: [Response], staleAfterSummary: Bool = false,
                         protected: Bool = false, nextRound: Bool = false,
                         userCapacity: Int? = nil, providerCapacity: Int? = nil,
                         nativeTools: Bool = false, completionResponses: [Response] = []) async throws -> Run {
        let host = UUID().uuidString.lowercased() + ".ordinary-h06.mycoder.test"
        let endpoint = "http://\(host)/v1"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        let wire = URLSession(configuration: config)
        let defaults = TestDefaults("ordinary-h06-wire")
        if let userCapacity {
            let key = ModelMetadataStore.key(providerID: "ordinary-test", modelID: "model")
            let data = try JSONEncoder().encode([key: ModelMetadataOverride(context: userCapacity)])
            defaults.set(data, forKey: ModelMetadataStore.storageKey)
        }
        Wire.setup(host, script)
        defer {
            wire.invalidateAndCancel()
            Wire.cleanup(host)
            defaults.removeDomain()
        }

        let telemetry = SendableBox<[String]>([])
        let messages: [DirectChatMessage] = [
            .init(role: "system", content: "Fixed system"),
            .init(role: "user", content: String(repeating: "old instruction ", count: 1000)),
            .init(role: "assistant", content: String(repeating: "old factual result ", count: 1000)),
            .init(role: "user", content: "latest user — exact"),
            .init(role: "assistant", content: "latest answer — exact"),
            .init(role: "user", content: "current user — must remain")
        ]
        let allowed = SendableBox(true)
        let summary = SummaryTransport(allowed: allowed, invalidate: staleAfterSummary, responses: completionResponses)
        let groups: [OrdinaryEstimatedCompactionFallback.Group] = [
            .init(id: Data("old".utf8), messageCount: 2, state: protected ? .protected : .completed),
            .init(id: Data("latest".utf8), messageCount: 2, state: .completed)
        ]
        let ordinary = OrdinaryDirectCompactionSession(chatID: Data("chat".utf8), turnID: UUID(), visitID: UUID(),
            layout: { actual in
                guard actual.count >= messages.count,
                      DirectChatClient.requestBody(model: "", messages: Array(actual.prefix(messages.count)))["messages"]
                      == DirectChatClient.requestBody(model: "", messages: messages)["messages"] else { return nil }
                return .init(leadingMessageCount: 1, priorGroups: groups, trailingMessageCount: actual.count - 5)
            }, authorizeRecovery: { _ in
                guard allowed.value else { throw DirectRouteInvalidated() }
            }, quotaProviders: [], quotaDefaults: defaults,
            capacityEvidence: providerCapacity.map { capacity -> OrdinaryDirectCompactionSession.CapacityEvidence in
                { _ in .providerAdvertised(tokens: capacity) }
            })
        let p = ModelCallParameters(maxTokens: 64)
        let tools = nativeTools ? [ToolSchema(name: "read_file", description: "fixture", parameters: ["type": "object"])] : nil
        var attempt = DirectTransportAttempt(baseURL: endpoint, apiKey: nil, providerID: "ordinary-test",
            model: "model", parameters: p, session: wire, quotaGate: nil,
            fallbackTransport: summary, silenceClock: .live)
        attempt.ordinaryCompaction = ordinary
        attempt.authorizeDispatch = {}
        attempt.diagnostics = OrdinaryH06DiagnosticFixture.sink(telemetry)
        let channel = AsyncThrowingStream<TransportEvent, Error>.makeStream()
        defer { channel.continuation.finish() }
        var results: [DirectChatResult] = []
        var failure: Error?
        do {
            results.append(try await attempt.send(.init(messages: messages, model: "model", tools: tools), to: channel.continuation))
            if nextRound {
                let extra = messages + [.init(role: "assistant", content: "appended first answer"),
                                        .init(role: "user", content: "appended host feedback")]
                results.append(try await attempt.send(.init(messages: extra, model: "model", tools: tools), to: channel.continuation))
            }
        } catch { failure = error }
        return Run(streamBodies: Wire.bodies(host), attemptLines: telemetry.value, summaryBodies: summary.bodies.value,
                   summaryURLs: summary.URLs.value, expectedBase: endpoint, error: failure,
                   results: results, messages: messages, parameters: p)
    }

    private func array(_ body: Data) throws -> [JSONValue] {
        try #require(JSONValue.parsedIfJSON(body)?["messages"]?.arrayValue)
    }

    @Test func exactRejectedBodyCompactsOnceAndCarriesOnlyVerifiedHostPrefixForward() async throws {
        let run = try await perform([.init(400, Self.contextError, retryAfter: "3"),
                                     .init(200, Self.cleanSSE), .init(200, Self.cleanSSE)], nextRound: true)
        #expect(run.error == nil)
        #expect(run.results.map(\.content) == ["done", "done"])
        try #require(run.streamBodies.count == 3)
        try #require(run.summaryBodies.count == 1)
        #expect(run.summaryURLs == [run.expectedBase + "/chat/completions"])
        OrdinaryH06DiagnosticFixture.assertReceipts(run.attemptLines, bodies: [run.streamBodies[0],
            run.summaryBodies[0], run.streamBodies[1], run.streamBodies[2]],
            reasons: ["not_reported", "ordinary_overflow_summary", "ordinary_compaction_successor", "not_reported"],
            causes: ["context_overflow", "not_reported", "not_reported", "not_reported"])
        let expected = try DirectChatClient.requestBody(model: "model", messages: run.messages,
            parameters: run.parameters, stream: true).encoded()
        #expect(run.streamBodies[0] == expected)
        let source = try array(run.streamBodies[0])
        let compact = try array(run.streamBodies[1])
        let next = try array(run.streamBodies[2])
        #expect(run.streamBodies[1].count < run.streamBodies[0].count)
        #expect(compact.count == source.count - 1)
        #expect(compact[0] == source[0])
        #expect(compact[1]["role"]?.stringValue == "assistant")
        #expect(compact[1]["content"]?.stringValue?.contains("old task completed") == true)
        #expect(Array(compact.dropFirst(2)) == Array(source.dropFirst(3)))
        #expect(Array(next.prefix(compact.count)) == compact)
        #expect(next.count == compact.count + 2)
        let summaryRoot = try #require(JSONValue.parsedIfJSON(run.summaryBodies[0]))
        #expect(summaryRoot["tools"] == nil)
        #expect(summaryRoot["stream"]?.boolValue == false)
        let summaryMessages = try array(run.summaryBodies[0])
        #expect(summaryMessages.count == 2)
        let summaryData = try #require(summaryMessages[1]["content"]?.stringValue)
        #expect(JSONValue.parsedIfJSON(Data(summaryData.utf8))?.arrayValue == Array(source[1..<3]))
    }

    @Test(arguments: [503, 413, 422, 400])
    func unprovedInputErrorNeverDropsHistoryOrPostsSummary(status: Int) async throws {
        let body = status == 400 ? #"{"error":{"code":"max_tokens","message":"context_length_exceeded"}}"# : Self.contextError
        let run = try await perform([.init(status, body)])
        if status == 503 {
            #expect(run.error is DirectChatError)
        } else {
            #expect((run.error as? OrdinaryUnsupportedWireRoute)?.status == status)
            #expect(run.error.map(RequestRetryPolicy.isRetryable) == false)
        }
        try #require(run.streamBodies.count == 1)
        #expect(run.summaryBodies.isEmpty)
        #expect(try array(run.streamBodies[0]).count == 6)
        OrdinaryH06DiagnosticFixture.assertReceipts(run.attemptLines, bodies: run.streamBodies,
            reasons: ["not_reported"], causes: ["http_error"])
    }

    @Test func secondPhysicalRejectionStopsWithoutGenericRetry() async throws {
        let run = try await perform([.init(400, Self.contextError), .init(400, Self.contextError)])
        #expect(run.error is OrdinaryCompactionInterrupted)
        #expect(run.error.map(RequestRetryPolicy.isRetryable) == false)
        try #require(run.summaryBodies.count == 1)
        try #require(run.streamBodies.count == 2)
    }

    @Test func changedRecoveryRouteStopsBeforeSuccessorPOST() async throws {
        let run = try await perform([.init(400, Self.contextError)], staleAfterSummary: true)
        #expect(run.error is OrdinaryCompactionInterrupted)
        try #require(run.summaryBodies.count == 1)
        try #require(run.streamBodies.count == 1)
        OrdinaryH06DiagnosticFixture.assertReceipts(run.attemptLines, bodies: run.streamBodies + run.summaryBodies,
            reasons: ["not_reported", "ordinary_overflow_summary"], causes: ["context_overflow", "not_reported"])
    }

    @Test func protectedOldestGroupPreventsSummaryOrRetry() async throws {
        let run = try await perform([.init(400, Self.contextError)], protected: true)
        #expect(run.error is OrdinaryCompactionInterrupted)
        #expect(run.summaryBodies.isEmpty)
        try #require(run.streamBodies.count == 1)
    }

    @Test(arguments: [405, 501])
    func explicitCompletionOnlyProviderRetainsActualHistoryAndTools(status: Int) async throws {
        let completion = #"{"choices":[{"message":{"role":"assistant","content":"plain completion"},"finish_reason":"stop"}]}"#
        let run = try await perform([.init(status, "{}")], nextRound: true, nativeTools: true,
                                    completionResponses: [.init(200, completion), .init(200, completion)])
        #expect(run.error == nil)
        #expect(run.results.map(\.content) == ["plain completion", "plain completion"])
        try #require(run.streamBodies.count == 1)
        try #require(run.summaryBodies.count == 2) // These exact posts are ordinary completions, not summaries.
        let first = try #require(JSONValue.parsedIfJSON(run.streamBodies[0]))
        let second = try #require(JSONValue.parsedIfJSON(run.summaryBodies[0]))
        let third = try array(run.summaryBodies[1])
        #expect(first["stream"]?.boolValue == true)
        #expect(second["stream"]?.boolValue == false)
        var expected = try #require(first.objectValue)
        expected["stream"] = .bool(false)
        #expect(try JSONValue.object(expected).encoded() == run.summaryBodies[0])
        #expect(Array(third.prefix(6)) == (try array(run.streamBodies[0])))
        #expect(third.count == 8)
        OrdinaryH06DiagnosticFixture.assertReceipts(run.attemptLines, bodies: run.streamBodies + run.summaryBodies,
            reasons: ["not_reported", "completion_fallback", "not_reported"], causes: ["http_error", "not_reported", "not_reported"])
    }

    @Test func completionFallbackThenTypedOverflowReportsEachPhysicalReason() async throws {
        let stop = #"{"choices":[{"message":{"role":"assistant","content":"done"},"finish_reason":"stop"}]}"#
        let run = try await perform([.init(405, "{}")], completionResponses: [.init(400, Self.contextError),
            .init(200, stop), .init(200, stop)])
        #expect(run.error == nil && run.results.first?.content == "done")
        try #require(run.streamBodies.count == 1 && run.summaryBodies.count == 3)
        OrdinaryH06DiagnosticFixture.assertReceipts(run.attemptLines, bodies: run.streamBodies + run.summaryBodies,
            reasons: ["not_reported", "completion_fallback", "ordinary_overflow_summary", "ordinary_compaction_successor"],
            causes: ["http_error", "context_overflow", "not_reported", "not_reported"])
    }

    @Test func nativeUnsupportedHTTP400DoesNotRewriteOrRepeatTools() async throws {
        let bad = #"{"error":{"code":"unsupported_tools","type":"invalid_request_error","param":"tools","message":"fixture unsupported native tools"}}"#
        let run = try await perform([.init(400, bad)], nativeTools: true)
        #expect((run.error as? OrdinaryUnsupportedWireRoute)?.status == 400)
        #expect(run.error.map(RequestRetryPolicy.isRetryable) == false)
        try #require(run.streamBodies.count == 1)
        #expect(run.summaryBodies.isEmpty)
        let actual = try #require(JSONValue.parsedIfJSON(run.streamBodies[0]))
        #expect(actual["tools"]?.arrayValue?.count == 1)
        #expect(try array(run.streamBodies[0]).count == 6)
    }

    @Test func genuineOutputTailIsNotInputCompactionOrGenericRetry() async throws {
        let run = try await perform([.init(200, Self.tailSSE)])
        #expect(run.error == nil)
        #expect(run.results.first?.finishReason == "length")
        #expect(run.results.first?.content == "actual output tail")
        try #require(run.streamBodies.count == 1)
        #expect(run.summaryBodies.isEmpty)
        #expect(try array(run.streamBodies[0]).count == 6)
    }

    @Test func knownLargeCapacitySendsUnchangedThroughActualPOST() async throws {
        let run = try await perform([.init(200, Self.cleanSSE)], userCapacity: 20_000)
        #expect(run.error == nil)
        try #require(run.streamBodies.count == 1)
        #expect(run.summaryBodies.isEmpty)
        let expected = try DirectChatClient.requestBody(model: "model",
            messages: run.messages, parameters: run.parameters, stream: true).encoded()
        #expect(run.streamBodies[0] == expected)
    }

    @Test(arguments: [true, false])
    func knownNearCapacityCompactsBeforeFirstOrdinaryPOST(userOverride: Bool) async throws {
        let run = try await perform([.init(200, Self.cleanSSE)],
            userCapacity: userOverride ? 11_500 : nil, providerCapacity: userOverride ? nil : 11_500)
        #expect(run.error == nil)
        try #require(run.summaryBodies.count == 1)
        try #require(run.streamBodies.count == 1)
        let original = try DirectChatClient.requestBody(model: "model",
            messages: run.messages, parameters: run.parameters, stream: true).encoded()
        let raw = try array(original)
        let filtered = try array(run.streamBodies[0])
        #expect(run.streamBodies[0].count < original.count)
        #expect(filtered[0] == raw[0])
        #expect(filtered[1]["role"]?.stringValue == "assistant")
        #expect(filtered[1]["content"]?.stringValue?.contains("old task completed") == true)
        #expect(Array(filtered.dropFirst(2)) == Array(raw.dropFirst(3)))
        let command = try array(run.summaryBodies[0])
        OrdinaryH06DiagnosticFixture.assertReceipts(run.attemptLines, bodies: run.summaryBodies + run.streamBodies,
            reasons: ["ordinary_preflight_summary", "ordinary_compaction_successor"], causes: ["not_reported", "not_reported"])
        let summaryInput = try #require(command[1]["content"]?.stringValue)
        #expect(JSONValue.parsedIfJSON(Data(summaryInput.utf8))?.arrayValue == Array(raw[1..<3]))
    }

    /// Actual single-POST adapter, not a scripted TransportEvent stream.
    /// Intentionally no retry runner here: any additional body must arise
    /// from TurnEngine's captured typed output iteration.
    private final class EnginePhysicalTransport: ChatTransport, @unchecked Sendable {
        let attempt: DirectTransportAttempt
        let iterations = SendableBox<[OrdinaryPhysicalIteration]>([])
        init(_ attempt: DirectTransportAttempt) { self.attempt = attempt }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            iterations.mutate { $0.append(request.ordinaryIteration) }
            return DirectTransportAttempt.events { [attempt] continuation in
                try await attempt.send(request, to: continuation)
            }
        }
    }
    private final class NeverExecute: TurnToolExecuting, TurnApprovalGate, Sendable {
        let executions = SendableBox(0)
        let approvals = SendableBox(0)
        func execute(_ call: WebToolCall) async -> String {
            executions.mutate { $0 += 1 }
            return "unexpected"
        }
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            approvals.mutate { $0 += 1 }; return .deny(reason: "unexpected")
        }
    }

    private struct EngineRun {
        let bodies: [Data]
        let attemptLines: [String]
        let summaryCount: Int
        let iterations: [OrdinaryPhysicalIteration]
        let snapshots: [OrdinaryWireHistory.Turn]
        let display: [TurnEvent]
        let result: TurnEngine.Completion?
        let error: Error?
        let executions: Int
        let approvals: Int
    }

    private func runEngine(_ script: [Response], native: Bool = false) async throws -> EngineRun {
        let host = UUID().uuidString.lowercased() + ".ordinary-h06.mycoder.test"
        let endpoint = "http://\(host)/v1"
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        let wire = URLSession(configuration: config)
        let defaults = TestDefaults("ordinary-h06-engine-tail")
        Wire.setup(host, script)
        defer {
            wire.invalidateAndCancel()
            Wire.cleanup(host)
            defaults.removeDomain()
        }
        let messages: [DirectChatMessage] = [
            .init(role: "system", content: "fixed harness"),
            .init(role: "user", content: "old task"), .init(role: "assistant", content: "done old task"),
            .init(role: "user", content: "newer task"), .init(role: "assistant", content: "done newer task"),
            .init(role: "user", content: "current request")
        ]
        let groups: [OrdinaryEstimatedCompactionFallback.Group] = [
            .init(id: Data("old".utf8), messageCount: 2, state: .completed),
            .init(id: Data("newer".utf8), messageCount: 2, state: .completed)
        ]
        let turnID = UUID()
        let ordinary = OrdinaryDirectCompactionSession(chatID: Data("chat".utf8), turnID: turnID, visitID: UUID(),
            layout: { actual in
                guard actual.count >= messages.count,
                      DirectChatClient.requestBody(model: "", messages: Array(actual.prefix(messages.count)))["messages"]
                        == DirectChatClient.requestBody(model: "", messages: messages)["messages"] else { return nil }
                return .init(leadingMessageCount: 1, priorGroups: groups, trailingMessageCount: actual.count - 5)
            }, authorizeRecovery: { _ in }, quotaProviders: [], quotaDefaults: defaults)
        let summary = SummaryTransport(allowed: SendableBox(true), invalidate: false, responses: [])
        let telemetry = SendableBox<[String]>([])
        var attempt = DirectTransportAttempt(baseURL: endpoint, apiKey: nil, providerID: "ordinary-tail-model",
            model: "model", parameters: .init(maxTokens: 64), session: wire, quotaGate: nil,
            fallbackTransport: summary, silenceClock: .live)
        attempt.ordinaryCompaction = ordinary
        attempt.authorizeDispatch = {}
        attempt.diagnostics = OrdinaryH06DiagnosticFixture.sink(telemetry)

        let transport = EnginePhysicalTransport(attempt)
        let gate = NeverExecute()
        let engine = TurnEngine(transport: transport, executor: gate, approvals: gate)
        let log = SendableBox<[OrdinaryWireHistory.Turn]>([])
        let display = SendableBox<[TurnEvent]>([])
        let capture = OrdinaryWireTurnCapture(owner: .init(sessionID: "chat", userID: "current-row",
            assistantID: "assistant-row", attemptID: turnID),
            currentUser: .init(sessionID: "chat", rowID: "current-row", content: .init("current request")),
            checkpoint: { receipt in log.mutate { $0.append(receipt.turn) } })
        let tools = native ? [ToolSchema(name: "read_file", description: "fixture", parameters: ["type": "object"])] : nil
        let value: TurnEngine.Completion?
        let error: Error?
        do {
            value = try await engine.run(.init(messages: messages, model: "model", tools: tools),
                maxIterations: 4, historyCapture: capture, onEvent: { event in display.mutate { $0.append(event) } })
            error = nil
        } catch let caught {
            value = nil
            error = caught
        }
        return .init(bodies: Wire.bodies(host), attemptLines: telemetry.value, summaryCount: summary.bodies.value.count,
            iterations: transport.iterations.value, snapshots: log.value, display: display.value,
            result: value, error: error, executions: gate.executions.value, approvals: gate.approvals.value)
    }

    @Test func confirmedOutputLimitContinuesInOneNewPhysicalIterationAndExactHostLedger() async throws {
        let start = #"data: {"choices":[{"delta":{"content":"Beginning "},"finish_reason":"length"}]}"# + "\n\ndata: [DONE]\n\n"
        let end = #"data: {"choices":[{"delta":{"content":"ending."},"finish_reason":"stop"}]}"# + "\n\ndata: [DONE]\n\n"
        let run = try await runEngine([.init(200, start), .init(200, end)])
        #expect(run.error == nil)
        #expect(run.result == .finalAnswer)
        #expect(run.iterations == [.normal, .confirmedOutputContinuation])
        try #require(run.bodies.count == 2)
        OrdinaryH06DiagnosticFixture.assertReceipts(run.attemptLines, bodies: run.bodies,
            reasons: ["not_reported", "reported_output_limit_tail"], causes: ["not_reported", "not_reported"])
        #expect(run.summaryCount == 0)
        #expect(run.approvals == 0 && run.executions == 0)
        let first = try array(run.bodies[0])
        let second = try array(run.bodies[1])
        #expect(Array(second.prefix(first.count)) == first)
        #expect(second.count == first.count + 2)
        #expect(second[first.count]["role"]?.stringValue == "assistant")
        #expect(second[first.count]["content"]?.stringValue == "Beginning ")
        let last = try #require(run.snapshots.last)
        #expect(last.state == .completed)
        let actual = last.events.compactMap { value -> String? in
            if case .assistant(let content) = value.event { return content.text }
            return nil
        }
        #expect(actual == ["Beginning ", "ending."]) // no aggregate in the stored wire
        let notes = last.events.compactMap { value -> OrdinaryWireHistory.HostNote? in
            if case .host(let note) = value.event { return note }
            return nil
        }
        let note = try #require(notes.first)
        #expect(notes.count == 1)
        #expect(note.kind == .outputContinuation)
        let projected = try OrdinaryWireHistory.projectHost(note).message
        let exactHost = try #require(DirectChatClient.requestBody(model: "model", messages: [projected])["messages"]?.arrayValue?.first)
        #expect(second.last == exactHost)
        let shown = run.display.compactMap { event -> String? in
            if case .text(let value) = event { return value }
            return nil
        }
        #expect(shown.last == "Beginning ending.")
    }

    @Test func unconfirmedOutputTailEOFDoesNotReplayOrLosePriorPartial() async throws {
        let start = #"data: {"choices":[{"delta":{"content":"Preserve this partial"},"finish_reason":"length"}]}"# + "\n\ndata: [DONE]\n\n"
        let run = try await runEngine([.init(200, start), .init(200, "")])
        #expect(run.error is DirectStreamPartialReplyInterrupted)
        #expect(run.error.map(RequestRetryPolicy.isRetryable) == false)
        #expect(run.iterations == [.normal, .confirmedOutputContinuation])
        try #require(run.bodies.count == 2)
        #expect(run.summaryCount == 0)
        #expect(run.executions == 0)
        let last = try #require(run.snapshots.last)
        #expect(last.state == .interrupted)
        let actual = last.events.compactMap { value -> String? in
            if case .assistant(let c) = value.event { return c.text }
            return nil
        }
        #expect(actual == ["Preserve this partial"])
    }

    @Test func nativeFragmentAtOutputLimitIsNotExecutedOrContinued() async throws {
        let truncated = #"data: {"choices":[{"delta":{"content":"partial tool response","tool_calls":[{"index":0,"id":"unfinished","type":"function","function":{"name":"read_file","arguments":"{"}}]},"finish_reason":"length"}]}"# + "\n\ndata: [DONE]\n\n"
        let run = try await runEngine([.init(200, truncated)], native: true)
        #expect(run.error is DirectStreamPartialReplyInterrupted || run.error is DirectStreamContinuationRefused)
        #expect(run.iterations == [.normal])
        try #require(run.bodies.count == 1)
        #expect(run.summaryCount == 0)
        #expect(run.executions == 0 && run.approvals == 0)
        let last = try #require(run.snapshots.last)
        #expect(last.state == (run.error is DirectStreamPartialReplyInterrupted ? .interrupted : .failed))
        #expect(!last.events.contains(where: { if case .native = $0.event { return true }
            return false }))
    }

    @Test func exactRepeatedLongProviderFragmentStopsWithoutDisplayDuplication() async throws {
        let long = String(repeating: "Exact long partial text 0123456789 ", count: 40)
        #expect(long.utf8.count > 500)
        func frame(_ reason: String) throws -> String {
            let chunk: JSONValue = ["choices": .array([["delta": ["content": .string(long)],
                                                         "finish_reason": .string(reason)]])]
            return "data: " + String(decoding: try chunk.encoded(), as: UTF8.self) + "\n\ndata: [DONE]\n\n"
        }
        let run = try await runEngine([.init(200, try frame("length")), .init(200, try frame("stop"))])
        #expect(run.error == nil)
        #expect(run.result == .noFinalAnswer)
        #expect(run.iterations == [.normal, .confirmedOutputContinuation])
        try #require(run.bodies.count == 2)
        #expect(run.summaryCount == 0 && run.executions == 0)
        let last = try #require(run.snapshots.last)
        #expect(last.state == .interrupted)
        let actual = last.events.compactMap { value -> String? in
            if case .assistant(let content) = value.event { return content.text }
            return nil
        }
        #expect(actual == [long, long]) // preserve actual duplicate provider bytes as evidence
        let displayed = run.display.compactMap { event -> String? in
            if case .text(let value) = event { return value }
            return nil
        }
        #expect(displayed.last == long)
    }

    @Test func repeatedWholePriorFragmentWithFreshSuffixShowsOnlyNewSuffix() {
        let long = String(repeating: "αβ typed prior ", count: 80)
        let added = "fresh suffix"
        let replay = OrdinaryOutputDisplayLogic.project(previousAggregate: long, previousRaw: long,
                                                        currentRaw: long)
        #expect(replay.noProgress)
        #expect(replay.display == long)
        let prefix = OrdinaryOutputDisplayLogic.project(previousAggregate: long, previousRaw: long,
                                                        currentRaw: String(long.prefix(700)))
        #expect(prefix.noProgress)
        #expect(prefix.display == long)
        let result = OrdinaryOutputDisplayLogic.project(previousAggregate: long, previousRaw: long,
                                                         currentRaw: long + added)
        #expect(!result.noProgress)
        #expect(result.display == long + added)
    }
    @Test func compactSuccessorToolOnlyRealSSEIsPhysicallyAccepted() async throws {
        let native = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-real","type":"function","function":{"name":"read_file","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"# + "\n\ndata: [DONE]\n\n"
        let run = try await perform([.init(400, Self.contextError), .init(200, native)], nativeTools: true)
        #expect(run.error == nil)
        #expect(run.results.first?.toolCalls.first?.id == "call-real")
        #expect(run.results.first?.content == "")
        #expect(run.summaryBodies.count == 1 && run.streamBodies.count == 2)
    }

    @Test func malformedCompactSuccessorCannotAcceptOrTriggerAnotherSummary() async throws {
        let malformed = Self.cleanSSE.replacingOccurrences(of: "data: [DONE]", with: "data: not-json\n\ndata: [DONE]")
        let partialNative = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-real","function":{"name":"read_file","arguments":"{}"}},{"index":1,"id":"incomplete","function":{"arguments":"{"}}]},"finish_reason":"tool_calls"}]}"# + "\n\ndata: [DONE]\n\n"
        for raw in [malformed, partialNative] {
            let run = try await perform([.init(400, Self.contextError), .init(200, raw)], nativeTools: true)
            #expect(run.error is OrdinaryCompactionInterrupted)
            #expect(run.error.map(RequestRetryPolicy.isRetryable) == false)
            #expect(run.summaryBodies.count == 1 && run.streamBodies.count == 2)
        }
    }
}
