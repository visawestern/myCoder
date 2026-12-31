import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Captured ACP source owns its physical request and retries", .serialized, .timeLimit(.minutes(1)))
struct CapturedACPSourceTests {
    private final class Wire: URLProtocol {
        struct Receipt: Sendable {
            let url: String
            let method: String?
            let authorization: String?
            let body: Data
        }
        struct State: Sendable {
            var receipts: [Receipt] = []
            var emptyFirst = false
            var holdFirst = false
            var gate = DispatchSemaphore(value: 0)
        }
        static let state = Mutex(State())

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        private func body() -> Data {
            if let bytes = request.httpBody { return bytes }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            let capacity = buffer.count
            while true {
                let count = stream.read(&buffer, maxLength: capacity)
                if count <= 0 { break }
                result.append(contentsOf: buffer.prefix(count))
            }
            return result
        }

        override func startLoading() {
            guard let url = request.url else { return }
            let bytes = body()
            let (empty, held, gate) = Self.state.withLock { state in
                let first = state.receipts.isEmpty
                state.receipts.append(.init(url: url.absoluteString, method: request.httpMethod,
                    authorization: request.value(forHTTPHeaderField: "Authorization"), body: bytes))
                return (first && state.emptyFirst, first && state.holdFirst, state.gate)
            }
            if held && gate.wait(timeout: .now() + 8) != .success {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
                return
            }
            let text = empty ? "" : "Original ACP reply"
            let json = """
            {"id":"synthetic-acp","object":"chat.completion","created":1,"model":"reported-A","choices":[
              {"index":0,"message":{"role":"assistant","content":"\(text)"},"finish_reason":"stop"}],
              "usage":{"prompt_tokens":3,"completion_tokens":4}}
            """
            guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
            else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    @MainActor private final class Owner {
        var catalog: [CustomProvider]
        let phases: TurnPhaseCenter
        let turn: TurnPhaseCenter.Turn

        init(_ catalog: [CustomProvider]) {
            self.catalog = catalog
            let center = TurnPhaseCenter()
            phases = center
            turn = center.begin(sessionID: "original-A", assistantID: "assistant-A")
        }

        func authorize(_ source: CapturedACPSource) throws {
            guard phases.isActive(turn) else { throw CancellationError() }
            try source.validate(custom: catalog, local: [])
        }
    }

    private func provider(id: String = "acp-A", url: String = "https://acp-original-a.invalid/v1",
                          key: String = "synthetic-key-A") -> CustomProvider {
        .init(id: id, name: "Synthetic ACP", type: .acp, baseURL: url, apiKey: key,
              models: ["model-A"], acpEnabled: true)
    }

    private func capture(_ item: CustomProvider, route: SendRoute = .acp,
                         others: [CustomProvider] = [], local: [LocalProviderConfig] = []) -> CapturedACPSource? {
        CapturedACPSource.capture(route: route, providerID: item.id, model: "model-A", mode: .plan,
            variant: "fixture-variant-A", parameters: .init(temperature: 0.25, maxTokens: 47),
            custom: [item] + others, local: local)
    }

    private func makeSession(emptyFirst: Bool = false, holdFirst: Bool = false) -> URLSession {
        Wire.state.withLock { $0 = .init(emptyFirst: emptyFirst, holdFirst: holdFirst) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Wire.self]
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration)
    }

    @Test func requiresExactEnabledACPAndNeverBorrowsOtherRoute() throws {
        let a = provider()
        #expect(capture(a, route: .mimoServe) == nil)
        #expect(capture(a, route: .none) == nil)
        #expect(capture(a, route: .openAICompatible(baseURL: a.baseURL, apiKey: nil, model: "model-A")) == nil)
        #expect(capture(a, others: [a]) == nil)
        #expect(capture(a, local: [.init(id: a.id, kind: .strata)]) == nil)
        var disabled = a
        disabled.isEnabled = false
        #expect(capture(disabled) == nil)
        var changedType = a
        changedType.acpEnabled = false
        #expect(capture(changedType) == nil)
        let nfc = provider(id: "acp-é")
        let alias = provider(id: "acp-e\u{0301}")
        #expect(capture(nfc, others: [alias]) == nil)
        let source = try #require(capture(a))
        try source.validate(custom: [provider(id: "acp-B"), a], local: [])
        #expect(throws: DirectRouteInvalidated.self) { try source.validate(custom: [disabled], local: []) }
        #expect(throws: DirectRouteInvalidated.self) { try source.validate(custom: [changedType], local: []) }
        #expect(throws: DirectRouteInvalidated.self) {
            try source.validate(custom: [provider(url: "https://acp-other.invalid/v1")], local: [])
        }
        #expect(throws: DirectRouteInvalidated.self) {
            try source.validate(custom: [provider(key: "new-synthetic-key")], local: [])
        }
        #expect(throws: DirectRouteInvalidated.self) { try source.validate(custom: [a, a], local: []) }
    }

    @Test func originalSourceTransmitsOriginalModeVariantAndParameters() async throws {
        let a = provider()
        let b = provider(id: "acp-B", url: "https://acp-foreign-b.invalid/v1", key: "synthetic-key-B")
        let source = try #require(capture(a))
        let owner = Owner([b, a])
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let reply = try await source.reply(messages: [.init(role: "user", content: "Original prompt A")], retryNow: nil,
            authorizeDispatch: { try owner.authorize(source) }, session: session,
            onRetry: { _ in Issue.record("Unexpected ACP retry") })
        #expect(reply.text == "Original ACP reply")
        let receipts = Wire.state.withLock { $0.receipts }
        try #require(receipts.count == 1)
        let request = receipts[0]
        #expect(request.url == "https://acp-original-a.invalid/v1/chat/completions")
        #expect(request.method == "POST" && request.authorization == "Bearer synthetic-key-A")
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["model"] as? String == "model-A")
        #expect(body["agent"] as? String == "plan")
        #expect(body["variant"] as? String == "fixture-variant-A")
        #expect(body["temperature"] as? Double == 0.25 && body["max_tokens"] as? Int == 47)
        #expect(body["tools"] == nil && body["stream"] as? Bool == false)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1 && messages[0]["content"] as? String == "Original prompt A")
        #expect(reply.usage?.providerID == a.id && reply.usage?.modelID == "reported-A")
    }

    @Test func changedSourceBeforeFirstPOSTDeclinesWithoutRetry() async throws {
        let source = try #require(capture(provider()))
        let owner = Owner([provider(key: "changed-key")])
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        await #expect(throws: DirectRouteInvalidated.self) {
            try await source.reply(messages: [.init(role: "user", content: "Original A")], retryNow: nil,
                authorizeDispatch: { try owner.authorize(source) }, session: session,
                onRetry: { _ in Issue.record("Invalidated owner must not retry") })
        }
        #expect(Wire.state.withLock { $0.receipts.isEmpty })
    }

    @Test func sourceChangeDuringRetryCannotSendSecondPOST() async throws {
        let a = provider()
        let source = try #require(capture(a))
        let owner = Owner([a])
        let signal = RetryNowSignal()
        let session = makeSession(emptyFirst: true)
        defer { session.invalidateAndCancel() }
        await #expect(throws: DirectRouteInvalidated.self) {
            try await source.reply(messages: [.init(role: "user", content: "Original A")], retryNow: signal,
                authorizeDispatch: { try owner.authorize(source) }, session: session,
                onRetry: { _ in
                    await MainActor.run { owner.catalog = [] }
                    signal.request()
                })
        }
        #expect(Wire.state.withLock { $0.receipts.count } == 1)
    }

    @Test(arguments: [false, true])
    func lateResponseCannotSurviveChangedOwner(stop: Bool) async throws {
        let a = provider()
        let source = try #require(capture(a))
        let owner = Owner([a])
        let session = makeSession(holdFirst: true)
        let gate = Wire.state.withLock { $0.gate }
        let task = Task { @MainActor in
            try await source.reply(messages: [.init(role: "user", content: "Original A")], retryNow: nil,
                authorizeDispatch: { try owner.authorize(source) }, session: session,
                onRetry: { _ in Issue.record("Stale reply must not retry") })
        }
        defer { gate.signal(); task.cancel(); session.invalidateAndCancel() }
        for _ in 0..<150 {
            if Wire.state.withLock({ !$0.receipts.isEmpty }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(Wire.state.withLock { $0.receipts.count } == 1)
        if stop { _ = owner.phases.move(to: .cancelled, for: owner.turn) }
        else { owner.catalog = [] }
        gate.signal()
        if stop {
            await #expect(throws: CancellationError.self) { try await task.value }
        } else {
            await #expect(throws: DirectRouteInvalidated.self) { try await task.value }
        }
        #expect(Wire.state.withLock { $0.receipts.count } == 1)
    }
}
