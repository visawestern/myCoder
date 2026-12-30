import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Verifies the actual wire after the actual stored prior digest read and
/// eight-worker material ordering. No mounted UI or live provider is claimed.
@MainActor
@Suite("Point compiled current-only wire with persisted material order")
struct PointMaterialPhysicalWireTests {
    private let system = "SYNTHETIC_STABLE_SYSTEM"

    @Test("Two compiled requests preserve the exact usable prefix and place only the new human query last",
          arguments: [ContextMode.pointContext, ContextMode.orchestrator])
    func twoPhysicalRequests(mode: ContextMode) async throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = "/synthetic/point-wire-" + UUID().uuidString
        let sessionID = UUID().uuidString
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: sessionID, projectId: root, title: "Synthetic", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let generation = try #require(db.startupReadReceipt)

        let a = ContextSection(title: "Repeated evidence", body: "STABLE_ALPHA e\u{0301}")
        let b = ContextSection(title: "Repeated evidence", body: "STABLE_BETA")
        let stable = [a, b] + (3...8).map { ContextSection(title: "Stable title \($0)", body: "STABLE_BODY_\($0)") }
        let old = ContextSection(title: "Changed", body: "OLD_CHANGED_BODY")
        let removed = ContextSection(title: "Removed", body: "REMOVED_BODY")
        let changed = ContextSection(title: old.title, body: "NEW_CHANGED_BODY")
        let added = ContextSection(title: "Added", body: "NEW_ADDED_BODY")
        let firstQuery = "ONLY_FIRST_HUMAN_QUERY"
        let secondQuery = "ONLY_SECOND_HUMAN_QUERY e\u{0301}"
        let first = await prepare(stable + [old, removed], query: firstQuery, previous: [])
        let host = UUID().uuidString.lowercased() + ".point-wire.invalid"
        Wire.register(host)
        defer { Wire.remove(host) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Wire.self]
        let network = URLSession(configuration: configuration)
        defer { network.invalidateAndCancel() }
        let fallback = NoFallback()
        let transport = RotatingChatTransport(targets: [.init(providerID: "fixture-provider",
            baseURL: "https://" + host + "/v1", apiKey: nil, model: "fixture-model")],
            session: network, fallbackTransport: fallback,
            rotationSleep: { _ in throw CancellationError() })
        // The real user metadata + request event are committed through the same
        // storage boundary as the UI before the first physical POST.
        let firstDate = Date(timeIntervalSince1970: 100)
        var send = MessageSendInfo(modelID: "fixture-model", providerID: "fixture-provider", tools: [], sentAt: firstDate)
        send.pointRequest = .init(requestID: "request-first", userID: "user-first", assistantID: "assistant-first",
            mode: mode, recordedAt: firstDate, sessionID: sessionID, projectRoot: root,
            prompt: firstQuery, materials: first.materials, sources: [], omitted: 0)
        let savedFirst = Message(id: "user-first", role: .user, content: firstQuery, parts: [.text(firstQuery)],
            sendInfo: send, timestamp: firstDate)
        try #require(bridge.saveMessageReportingFailure(savedFirst, sessionId: sessionID))
        try await post(first, transport: transport)
        try #require(bridge.saveMessageReportingFailure(Message(id: "assistant-first", role: .assistant,
            content: "ONLY_PREVIOUS_ASSISTANT_REPLY", isFinished: true, timestamp: Date(timeIntervalSince1970: 101)), sessionId: sessionID))
        let current = Message(id: "user-second", role: .user, content: secondQuery, parts: [.text(secondQuery)],
                              timestamp: Date(timeIntervalSince1970: 102))
        try #require(bridge.saveMessageReportingFailure(current, sessionId: sessionID))
        let scope = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root, expectedGeneration: generation)
        let previous = try await bridge.preparePreviousPointMaterialReceipt(owner: scope.owner,
            expectedStorage: scope.storage, currentUserID: current.id, rawAuthoredText: secondQuery,
            currentRequestID: "request-second", mode: mode)
        try #require(previous == first.materials)
        let second = await prepare([changed] + Array(stable.reversed()) + [added], query: secondQuery, previous: previous)
        #expect(second.materials.prefix(8).allSatisfy { $0.status == .unchanged })
        #expect(Array(second.materials.prefix(8).map(\.key)) == first.materials.prefix(8).map(\.key))
        try await post(second, transport: transport)

        let bodies = Wire.requests(host)
        try #require(bodies.count == 2)
        let sentFirst = try physicalText(bodies[0])
        let sentSecond = try physicalText(bodies[1])
        let retainedPrefix = stable.map { "## " + $0.title + "\n" + $0.body }.joined(separator: "\n\n") + "\n\n"
        #expect(sentFirst.utf8.starts(with: retainedPrefix.utf8) && sentSecond.utf8.starts(with: retainedPrefix.utf8))
        #expect(sentFirst.utf8.elementsEqual(first.preparation.modelText.utf8))
        #expect(sentSecond.utf8.elementsEqual(second.preparation.modelText.utf8))
        #expect(sentFirst.hasSuffix("## Request\n" + firstQuery))
        #expect(sentSecond.hasSuffix("## Request\n" + secondQuery))
        #expect(sentSecond.components(separatedBy: secondQuery).count == 2)
        #expect(sentSecond.contains("## Changed\n" + changed.body + "\n\n## Added\n" + added.body))
        for absent in [firstQuery, old.body, removed.body, "ONLY_PREVIOUS_ASSISTANT_REPLY", "OLD_HISTORY_NEVER_SEND"] {
            #expect(!sentSecond.contains(absent))
        }
        #expect(fallback.requests.withLock { $0 } == 0)
    }

    private func prepare(_ evidence: [ContextSection], query: String,
                         previous: [PointRequestSnapshot.Material]) async -> PointMaterialPreparation.Result {
        let sections = [ContextSection(title: "Запрос", body: query),
                        ContextSection(title: "История чата", body: "OLD_HISTORY_NEVER_SEND")] + evidence
        let pack = CompiledContextPack(sections: sections, citations: [], unknowns: [],
            manifest: .init(included: [], dropped: [], considered: 0), estimatedTokens: 0,
            text: "SYNTHETIC_INPUT", memoryIDs: [], ledgerSummary: nil, planStatus: nil,
            systemPrompt: system, language: .english)
        return await PointMaterialPreparation.prepare(.init(modelText: pack.text, pack: pack, status: .compiled),
                                                      previous: previous, workers: 8)
    }

    private func post(_ result: PointMaterialPreparation.Result, transport: RotatingChatTransport) async throws {
        try #require(result.preparation.onlyCurrentRequest)
        let text = result.preparation.modelText
        let parts = MessagePartsBuilder.build(text: text, files: [], images: []).compactMap(\.openAICompatible)
        let messages = ChatHistoryBuilder.messages(systemPrompt: system, priorTurns: [], userText: text, parts: parts)
        var events: [TransportEvent] = []
        for try await event in try await transport.stream(.init(messages: messages, model: "fixture-model")) {
            events.append(event)
        }
        #expect(events.contains(.text("fixture")) && events.contains(.finish(reason: "stop")))
    }

    private func physicalText(_ body: Data) throws -> String {
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let rows = try #require(object["messages"] as? [[String: Any]])
        try #require(rows.count == 2 && rows.map { $0["role"] as? String } == ["system", "user"])
        let sentSystem = try #require(rows.first?["content"] as? String)
        #expect(sentSystem.utf8.elementsEqual(system.utf8))
        let content = try #require(rows.last?["content"] as? [[String: Any]])
        try #require(content.count == 1 && content[0]["type"] as? String == "text")
        return try #require(content[0]["text"] as? String)
    }

    private final class NoFallback: DirectChatTransport, Sendable {
        let requests = Mutex<Int>(0)
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            requests.withLock { $0 += 1 }; return nil
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            requests.withLock { $0 += 1 }; return nil
        }
    }

    private final class Wire: URLProtocol {
        private static let captured = Mutex<[String: [Data]]>([:])
        static func register(_ host: String) { captured.withLock { $0[host] = [] } }
        static func requests(_ host: String) -> [Data] { captured.withLock { $0[host] ?? [] } }
        static func remove(_ host: String) { captured.withLock { _ = $0.removeValue(forKey: host) } }
        // Every request from this isolated ephemeral session is intercepted;
        // unexpected URLs are refused, not forwarded to the network.
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url, let host = url.host, url.path == "/v1/chat/completions",
                  request.httpMethod == "POST", url.scheme == "https" else { refuse(); return }
            var bytes = request.httpBody ?? Data()
            if request.httpBody == nil, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                let capacity = 4096
                var buffer = [UInt8](repeating: 0, count: capacity)
                while true {
                    let count = stream.read(&buffer, maxLength: capacity)
                    if count < 0 { refuse(); return }
                    if count == 0 { break }
                    bytes.append(contentsOf: buffer.prefix(count))
                }
            }
            let accepted = Self.captured.withLock { scripts -> Bool in
                guard var rows = scripts[host], rows.count < 2, !bytes.isEmpty else { return false }
                rows.append(bytes); scripts[host] = rows; return true
            }
            guard accepted, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]) else { refuse(); return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("""
                data: {"choices":[{"delta":{"content":"fixture"}}]}

                data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

                data: [DONE]

                """.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        private func refuse() { client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)) }
        override func stopLoading() {}
    }
}
