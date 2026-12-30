#if DEBUG
import Foundation
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

/// Actual HTTP encoder/dispatch on the already mounted, exact-owner prepared
/// messages. This is a session-local synthetic transport, not a live service.
/// The caller supplies the production first-dispatch fences, never a permission.
@MainActor
enum MountedGuidancePhysicalEvidence {
    /// Compare the final owned preparation's presentation payload and optional
    /// saved compiled-context part to an actually intercepted request body.
    /// The pre-send API preview is a separate route, not claimed by this test.
    static func accepted(target: RotationTarget, messages: [DirectChatMessage], tools: [ToolSchema]?,
                         preparation: SendContextPreparation, rawPrompt: String, savedAudit: String? = nil,
                         canonical: CanonicalGuidanceWireExpectation? = nil, defaults: UserDefaults, authorize: @escaping @MainActor @Sendable (RotationTarget) throws -> Void) async throws {
        let captured = try await request(target: target, messages: messages, tools: tools,
                                         shouldSend: true, defaults: defaults, authorize: authorize)
        let body = try #require(captured)
        let rows = try #require(body["messages"]?.arrayValue)
        try #require(rows.count == 2 && messages.count == 2)
        let system = try #require(rows[0].objectValue?["content"]?.stringValue)
        let user = try exactUserText(rows[1])
        #expect(rows.compactMap { $0.objectValue?["role"]?.stringValue } == ["system", "user"])
        #expect(Data(system.utf8) == Data(messages[0].content.utf8))
        #expect(Data(user.utf8) == Data(preparation.modelText.utf8))
        #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        let presentation = ContextPreviewLogic.payload(message: rawPrompt, preparation: preparation,
                                                       stages: [], systemPrompt: messages[0].content)
        let modelText = try #require(presentation["modelText"] as? String)
        #expect(Data(modelText.utf8) == Data(user.utf8))
        #expect(presentation["modelTextBytes"] as? Int == user.utf8.count)
        #expect(presentation["systemPromptBytes"] as? Int == system.utf8.count)
        let audit = try #require(presentation["auditText"] as? String)
        try canonical?.verify(system: system, user: user, audit: audit)
        if let pack = preparation.pack {
            let expected = CompiledContextPack.join(system: system, text: user, language: pack.language)
            #expect(Data(audit.utf8) == Data(expected.utf8))
            let saved = try #require(savedAudit)
            #expect(Data(saved.utf8) == Data(expected.utf8))
        } else {
            // Normal preview presentation is labelled, not a second message
            // transmitted to the provider; the real wire has plain user text.
            #expect(savedAudit == nil)
            #expect(Data(audit.utf8) == Data(TurnDelivery.withSystem(system, modelText: "## Запрос\n" + user).utf8))
        }
    }

    /// Exact actual physical POST for an approved editorial appendix. Unlike
    /// ordinary preparation this keeps the compiler base and enriched user bytes separate.
    static func acceptedEditorial(target: RotationTarget, messages: [DirectChatMessage], tools: [ToolSchema]?,
        preparation: SendContextPreparation, enriched: PointGuidePreparation.Result, system: String, savedAudit: String,
        defaults: UserDefaults, authorize: @escaping @MainActor @Sendable (RotationTarget) throws -> Void,
        requestStarted: @escaping @MainActor () -> Void) async throws {
        let captured = try await request(target: target, messages: messages, tools: tools,
            shouldSend: true, defaults: defaults, authorize: authorize, requestStarted: requestStarted)
        let body = try #require(captured)
        let rows = try #require(body["messages"]?.arrayValue)
        try #require(rows.count == 2)
        let actualSystem = try #require(rows[0].objectValue?["content"]?.stringValue)
        let user = try exactUserText(rows[1])
        let pack = try #require(preparation.pack)
        let editorial = try #require(enriched.editorial)
        #expect(rows.compactMap { $0.objectValue?["role"]?.stringValue } == ["system", "user"])
        #expect(actualSystem.utf8.elementsEqual(system.utf8) && user.utf8.elementsEqual(enriched.text.utf8))
        #expect(user.utf8.starts(with: preparation.modelText.utf8))
        #expect(user.hasSuffix(editorial.supplement.renderedNote) && !actualSystem.contains(editorial.supplement.renderedNote))
        #expect(!actualSystem.contains("SYNTHETIC_UNTRUSTED_EDITORIAL_DECOY"))
        #expect(!user.contains("SYNTHETIC_UNTRUSTED_EDITORIAL_DECOY"))
        #expect(savedAudit.utf8.elementsEqual(CompiledContextPack.join(system: system,
            text: user, language: pack.language).utf8))
    }

    /// Exact physical ordinary wire is distinct from its local metadata report.
    static func acceptedOrdinaryMetadata(target: RotationTarget, messages: [DirectChatMessage], tools: [ToolSchema]?,
        system: String, rawPrompt: String, excluded: [String], defaults: UserDefaults,
        authorize: @escaping @MainActor @Sendable (RotationTarget) throws -> Void,
        requestStarted: @escaping @MainActor () -> Void) async throws {
        let captured = try await request(target: target, messages: messages, tools: tools,
            shouldSend: true, defaults: defaults, authorize: authorize, requestStarted: requestStarted)
        let body = try #require(captured)
        let rows = try #require(body["messages"]?.arrayValue)
        try #require(rows.count == 2)
        let actualSystem = try #require(rows[0].objectValue?["content"]?.stringValue)
        let user = try exactUserText(rows[1])
        #expect(rows.compactMap { $0.objectValue?["role"]?.stringValue } == ["system", "user"])
        #expect(actualSystem.utf8.elementsEqual(system.utf8) && user.utf8.elementsEqual(rawPrompt.utf8))
        #expect(excluded.allSatisfy { !actualSystem.contains($0) && !user.contains($0) })
    }

    /// A stale or foreign prepared row may not reach either fake HTTP or its
    /// fallback. Both the guard invocation and terminal error are observed.
    static func denied(target: RotationTarget, messages: [DirectChatMessage], tools: [ToolSchema]?,
                       defaults: UserDefaults, authorize: @escaping @MainActor @Sendable (RotationTarget) throws -> Void) async throws {
        let body = try await request(target: target, messages: messages, tools: tools,
                                     shouldSend: false, defaults: defaults, authorize: authorize)
        #expect(body == nil)
    }

    private static func exactUserText(_ row: JSONValue) throws -> String {
        let content = try #require(row.objectValue?["content"])
        if let text = content.stringValue { return text }
        let parts = try #require(content.arrayValue)
        try #require(parts.count == 1 && parts[0].objectValue?["type"]?.stringValue == "text")
        return try #require(parts[0].objectValue?["text"]?.stringValue)
    }

    /// All URLs in this isolated session are intercepted, including an
    /// unexpected URL. The exact synthetic loopback target cannot be forwarded.
    private static func request(target: RotationTarget, messages: [DirectChatMessage], tools: [ToolSchema]?,
                                shouldSend: Bool, defaults: UserDefaults,
                                authorize: @escaping @MainActor @Sendable (RotationTarget) throws -> Void,
                                requestStarted: (@MainActor () -> Void)? = nil)
        async throws -> [String: JSONValue]? {
        let ownedDefaults = try #require(defaults as? TestDefaults)
        try #require(ownedDefaults.suiteName.hasPrefix(TestDefaults.domainPrefix))
        try #require(target.baseURL == "http://127.0.0.1:1/v1")
        try #require(target.apiKey == nil || target.apiKey?.isEmpty == true)
        try #require(Wire.begin())
        defer { Wire.end() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wire.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let fallback = NoFallback()
        let admissions = Mutex<Int>(0)
        // Use the real physical attempt underneath RotatingChatTransport.
        // Explicit synthetic quota defaults/catalog are essential: the rotation
        // wrapper otherwise falls back to process-standard provider settings.
        var attempt = DirectTransportAttempt(baseURL: target.baseURL, apiKey: nil, providerID: target.providerID,
            model: target.model, parameters: .init(), session: session, quotaGate: nil,
            fallbackTransport: fallback, silenceClock: .live)
        attempt.ordinaryQuotaProviders = []
        attempt.ordinaryQuotaDefaults = ownedDefaults
        attempt.diagnostics = .init(isEnabled: { false }, log: { _ in })
        attempt.authorizeDispatch = {
            admissions.withLock { $0 += 1 }
            try authorize(target)
        }
        let turnRequest = TurnRequest(messages: messages, model: target.model, tools: tools)
        let stream = DirectTransportAttempt.events { sink in
            try await attempt.send(turnRequest, to: sink)
        }
        var events: [TransportEvent] = []
        var denied = false
        do {
            for try await event in stream {
                events.append(event)
                if case .requestStarted = event { requestStarted?() }
            }
        } catch let error as DirectRouteInvalidated {
            denied = true
            #expect(error == DirectRouteInvalidated())
        }
        #expect(admissions.withLock { shouldSend ? $0 >= 2 : $0 == 1 })
        #expect(fallback.requests.withLock { $0 } == 0)
        let captured = Wire.snapshot()
        if shouldSend {
            try #require(!denied && captured.attempts == 1 && captured.bodies.count == 1)
            #expect(events.contains(.requestStarted))
            #expect(events.contains(.text("mounted fixture")))
            #expect(events.contains(.finish(reason: "stop")))
            let body = try #require(try JSONValue.decode(captured.bodies[0]).objectValue)
            #expect(body["model"]?.stringValue?.utf8.elementsEqual(target.model.utf8) == true)
            #expect(body["messages"] == .array(messages.map { $0.openAIWireJSON() }))
            let expectedTools: JSONValue? = tools.flatMap { $0.isEmpty ? nil : .array($0.map(\.json)) }
            #expect(body["tools"] == expectedTools)
            return body
        }
        #expect(denied && captured.attempts == 0 && captured.bodies.isEmpty && !events.contains(.requestStarted)
                && !events.contains(.text("mounted fixture")) && !events.contains(.finish(reason: "stop")))
        return nil
    }

    private final class NoFallback: DirectChatTransport, Sendable {
        let requests = Mutex<Int>(0)
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            requests.withLock { $0 += 1 }
            return nil
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            requests.withLock { $0 += 1 }
            return nil
        }
    }

    private final class Wire: URLProtocol {
        struct Capture: Sendable {
            var attempts = 0
            var bodies: [Data] = []
        }
        private static let capture = Mutex<Capture?>(nil)
        static func begin() -> Bool {
            capture.withLock { value in
                guard value == nil else { return false }
                value = Capture()
                return true
            }
        }
        static func end() { capture.withLock { $0 = nil } }
        static func snapshot() -> Capture { capture.withLock { $0 ?? Capture() } }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let first = Self.capture.withLock { value -> Bool in
                guard var current = value else { return false }
                current.attempts += 1
                value = current
                return current.attempts == 1
            }
            guard first, let url = request.url, url.absoluteString == "http://127.0.0.1:1/v1/chat/completions",
                  request.httpMethod == "POST", request.value(forHTTPHeaderField: "Authorization") == nil,
                  let bytes = readBody(), !bytes.isEmpty else { refuse(); return }
            let accepted = Self.capture.withLock { value -> Bool in
                guard var current = value else { return false }
                current.bodies.append(bytes)
                value = current
                return true
            }
            guard accepted, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]) else { refuse(); return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("""
                data: {"choices":[{"delta":{"content":"mounted fixture"}}]}

                data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

                data: [DONE]

                """.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        private func readBody() -> Data? {
            let limit = 2_000_000
            if let body = request.httpBody { return body.count <= limit ? body : nil }
            guard let stream = request.httpBodyStream else { return nil }
            stream.open()
            defer { stream.close() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            let capacity = buffer.count
            while true {
                let count = stream.read(&buffer, maxLength: capacity)
                if count < 0 || count > limit - bytes.count { return nil }
                if count == 0 { return bytes }
                bytes.append(contentsOf: buffer.prefix(count))
            }
        }
        private func refuse() { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)) }
        override func stopLoading() {}
    }
}
#endif
