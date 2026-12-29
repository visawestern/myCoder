import Foundation
import SwiftUI
import Synchronization
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Actual owner-prepared ordinary chronology, H02/H05 writer and H06
/// URLSession.bytes boundary with a real local runtime, on synthetic files
/// and a private SQLite file exclusively. No live provider or user data.
@MainActor
@Suite("Ordinary end-to-end local read chronology and wire")
struct OrdinaryLocalHistoryIntegrationTests {
    enum Step: Sendable { case response(String), rejected(Int, String), hold }
    private struct Script: Sendable { var remaining: [Step]; var bodies: [Data] = [] }

    final class Wire: URLProtocol {
        private static let scripts = Mutex<[String: Script]>([:])
        static func setup(_ host: String, _ steps: [Step]) {
            scripts.withLock { $0[host] = .init(remaining: steps) }
        }
        static func bodies(_ host: String) -> [Data] { scripts.withLock { $0[host]?.bodies ?? [] } }
        static func remove(_ host: String) { scripts.withLock { _ = $0.removeValue(forKey: host) } }
        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".oag09.mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        private func body() -> Data {
            if let data = request.httpBody { return data }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open(); defer { stream.close() }
            let capacity = 4096
            var bytes = Data(), buffer = [UInt8](repeating: 0, count: capacity)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: capacity)
                guard count > 0 else { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            return bytes
        }
        override func startLoading() {
            guard let url = request.url, let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
            }
            let bytes = body()
            let step = Self.scripts.withLock { scripts -> Step? in
                guard var script = scripts[host] else { return nil }
                script.bodies.append(bytes)
                let step = script.remaining.isEmpty ? nil : script.remaining.removeFirst()
                scripts[host] = script
                return step
            }
            switch step {
            case .hold?: return // user Stop cancels the actual waiting POST
            case .response(let sse)?:
                guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(sse.utf8))
                client?.urlProtocolDidFinishLoading(self)
            case .rejected(let status, let body)?:
                guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            case nil:
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            }
        }
        override func stopLoading() {}
    }

    final class NoFallback: DirectChatTransport, Sendable {
        let attempts = Mutex<Int>(0)
        let bodies = Mutex<[Data]>([])
        let urls = Mutex<[String]>([])
        private let summaryReply: Data?
        private let holdSummary: Bool

        init(summaryReply: Data? = nil, holdSummary: Bool = false) {
            self.summaryReply = summaryReply
            self.holdSummary = holdSummary
        }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            attempts.withLock { $0 += 1 }
            bodies.withLock { $0.append(body) }
            urls.withLock { $0.append(url) }
            if holdSummary {
                // Cancellation-aware physical completion transport fixture. The
                // upper bound prevents a hung test if the Stop path regresses.
                do { try await Task.sleep(for: .seconds(15)) }
                catch { return nil }
                return nil
            }
            if let summaryReply { return (200, summaryReply) }
            return (500, Data())
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            attempts.withLock { $0 += 1 }; return nil
        }
    }

    /// The actual H06 physical POST, without a live account/rotation fallback.
    /// DirectTransportAttempt.events is the real cancellable streaming adapter.
    final class ActualTransport: ChatTransport, @unchecked Sendable {
        let endpoint: String
        let wire: URLSession
        let ordinary: OrdinaryDirectCompactionSession
        let authorize: DirectRequestDispatch.Authorization
        let fallback: NoFallback

        init(endpoint: String, wire: URLSession, ordinary: OrdinaryDirectCompactionSession,
             authorize: @escaping DirectRequestDispatch.Authorization, fallback: NoFallback) {
            self.endpoint = endpoint; self.wire = wire; self.ordinary = ordinary
            self.authorize = authorize; self.fallback = fallback
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            var attempt = DirectTransportAttempt(baseURL: endpoint, apiKey: nil, providerID: "oag09-synthetic",
                model: request.model, parameters: .init(maxTokens: 64), session: wire,
                quotaGate: nil, fallbackTransport: fallback, silenceClock: .live)
            attempt.ordinaryCompaction = ordinary
            attempt.authorizeDispatch = authorize
            attempt.diagnostics = .init(isEnabled: { false }, log: { _ in })
            return DirectTransportAttempt.events { sink in try await attempt.send(request, to: sink) }
        }
    }

    final class CountedReads: FileManager, @unchecked Sendable {
        let allowedRoot: String
        let paths = Mutex<[String]>([])
        let allowNextStep: Bool
        init(root: String, allowNextStep: Bool = false) {
            allowedRoot = root; self.allowNextStep = allowNextStep; super.init()
        }
        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            // Count even rejected discovery attempts before the private-path gate.
            paths.withLock { $0.append(path) }
            guard path == allowedRoot + "/snapshots" ||
                (allowNextStep && path == allowedRoot + "/next-step") else { throw CocoaError(.fileReadNoPermission) }
            return try super.contentsOfDirectory(atPath: path)
        }
    }

    final class RuntimeProbe: Sendable {
        let events = Mutex<[TurnEvent]>([])
    }

    @MainActor
    private final class Presenter: TurnApprovalPresenter {
        private(set) var count = 0
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) { count += approvals.count }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @MainActor
    final class Fixture {
        let base: URL
        let project: URL
        let sqlite: URL
        let owner: OrdinaryStoredHistoryOwner
        let reads: CountedReads
        let isProjectless: Bool
        var db: DatabaseManager
        var bridge: DatabaseBridge
        var store: MessageStore
        var phases: TurnPhaseCenter
        let defaults = TestDefaults("oag09-synthetic-no-user-settings")

        init(isProjectless: Bool = false, seedPairs: Int = 65, allowNextStep: Bool = false, seedReplyRepeat: Int = 1) throws {
            let base = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
                "mycoder-oag09-" + UUID().uuidString, isDirectory: true)
            let project = base.appendingPathComponent("project", isDirectory: true)
            let sqlite = base.appendingPathComponent("fixture.sqlite")
            let snapshots = project.appendingPathComponent("snapshots", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                try fm.createDirectory(at: snapshots, withIntermediateDirectories: true)
                try Data().write(to: snapshots.appendingPathComponent("one.fixture"))
                let db = DatabaseManager(preparingAt: sqlite)
                let bridge = DatabaseBridge(db: db, projectHomeDirectory: project)
                let phases = TurnPhaseCenter()
                let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
                let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-a",
                    storedProjectID: isProjectless ? ChatSession.standaloneProjectKey : project.path,
                    storedDirectory: isProjectless ? "" : project.path)
                if !isProjectless {
                    try db.insertProject(id: owner.storedProjectID, name: "Synthetic", path: project.path)
                }
                for chat in [owner.sessionID, "fixture-b"] {
                    try db.insertSession(id: chat, projectId: owner.storedProjectID, title: chat,
                                         directory: owner.storedDirectory)
                }
                for i in 0..<seedPairs {
                    try db.insertMessage(id: "old-u-\(i)", sessionId: owner.sessionID, role: "user",
                                         content: "old-q-\(i)", isFinished: true)
                    try db.insertMessage(id: "old-a-\(i)", sessionId: owner.sessionID, role: "assistant",
                                         content: seedReplyRepeat == 1 ? "old-r-\(i)" :
                                            String(repeating: "old-r-\(i) verified chronological result. ", count: seedReplyRepeat),
                                         isFinished: true)
                }
                store.currentSessionID = "fixture-b"
                store.append(.init(id: "foreign", role: .user, content: "FOREIGN_CHAT_NEVER_ON_WIRE",
                                   isFinished: true), to: "fixture-b")
                self.base = base; self.project = project; self.sqlite = sqlite; self.owner = owner
                self.db = db; self.bridge = bridge; self.store = store; self.phases = phases
                self.reads = CountedReads(root: project.path, allowNextStep: allowNextStep)
                self.isProjectless = isProjectless
            } catch {
                try? fm.removeItem(at: base)
                throw error
            }
        }

        func reopen() {
            db.disconnectForReset()
            let db = DatabaseManager(preparingAt: sqlite)
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: project)
            let phases = TurnPhaseCenter()
            let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
            store.currentSessionID = "fixture-b"
            self.db = db; self.bridge = bridge; self.store = store; self.phases = phases
        }

        func cleanup() {
            db.disconnectForReset()
            defaults.removeDomain()
            do { try FileManager.default.removeItem(at: base) }
            catch { Issue.record("synthetic fixture cleanup failed") }
        }

        func append(_ marker: String) throws {
            try Data().write(to: project.appendingPathComponent("snapshots/" + marker))
        }

        func prepare(id: String, text: String, system: String = "SYNTHETIC_FIXED_SYSTEM") async throws
            -> (TurnPhaseCenter.Turn, PreparedOrdinaryDirectHistory) {
            let userID = "u-" + id, assistantID = "a-" + id
            store.append(.init(id: userID, role: .user, content: text, isFinished: true), to: owner.sessionID)
            let turn = phases.begin(sessionID: owner.sessionID, assistantID: assistantID)
            store.append(.init(id: assistantID, role: .assistant, content: "", isStreaming: true), to: owner.sessionID)
            let prepared = try await OrdinaryDirectHistorySendService.prepare(
                .init(userID: userID, directory: owner.storedDirectory, rawAuthoredText: text, knownNotices: []),
                turn: turn, modelText: text, directParts: [], system: system, dialect: .native,
                bridge: bridge, store: store, phases: phases)
            try prepared.admitDispatch(store: store, phases: phases)
            return (turn, prepared)
        }

        func snapshot(_ prepared: PreparedOrdinaryDirectHistory) throws -> OrdinaryStoredHistorySnapshot {
            try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: prepared.binding.storage,
                                             includeOrdinaryWireLedger: true)
        }

        func makeTransport(prepared: PreparedOrdinaryDirectHistory, steps: [Step],
                           archiveEnabled: Bool = false, hostOverride: String? = nil, summaryReply: Data? = nil,
                           capacity: OrdinaryEstimatedCompactionFallback.Capacity = .providerAdvertised(tokens: 1_000_000),
                           holdSummary: Bool = false, recoveryDenied: Bool = false)
            -> (String, URLSession, ActualTransport, NoFallback) {
            let host = hostOverride ?? UUID().uuidString.lowercased() + ".oag09.mycoder.test"
            Wire.setup(host, steps)
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Wire.self]
            config.httpShouldSetCookies = false; config.httpCookieStorage = nil
            config.urlCredentialStorage = nil; config.urlCache = nil
            config.connectionProxyDictionary = [:]
            config.timeoutIntervalForRequest = 5; config.timeoutIntervalForResource = 5
            let session = URLSession(configuration: config)
            let validator = OrdinaryDirectHistoryPhysicalLayout(projection: prepared.projection)
            let phases = self.phases, store = self.store
            let authorization: DirectRequestDispatch.Authorization = {
                try prepared.admitDispatch(store: store, phases: phases)
            }
            let ordinary = OrdinaryDirectCompactionSession(chatID: Data(owner.sessionID.utf8),
                turnID: prepared.binding.turn.ordinaryWireAttemptID, visitID: UUID(),
                layout: { validator.layout(for: $0) }, authorizeRecovery: { _ in
                    try authorization()
                    if recoveryDenied { throw DirectRouteInvalidated() }
                },
                quotaProviders: [], quotaDefaults: defaults,
                capacityEvidence: { _ in capacity },
                archive: archiveEnabled ? OrdinaryCompactionArchiveSessionBinding(prepared: prepared) : nil)
            let fallback = NoFallback(summaryReply: summaryReply, holdSummary: holdSummary)
            return (host, session, ActualTransport(endpoint: "http://" + host + "/v1", wire: session,
                ordinary: ordinary, authorize: authorization, fallback: fallback), fallback)
        }

        func run(_ turn: TurnPhaseCenter.Turn, prepared: PreparedOrdinaryDirectHistory,
                 transport: ActualTransport, agentMode: AgentMode = .build,
                 nativeTools: [ToolSchema] = [.init(name: "list_dir", description: "synthetic read",
                                                    parameters: ["type": "object"])],
                 probe: RuntimeProbe? = nil) async throws -> TurnEngine.Completion {
            let phases = self.phases, store = self.store, root = project.path
            let presenter = Presenter()
            let executor = ProjectWebToolExecutor(projectRoot: root, fileManager: reads,
                sessionId: owner.sessionID, messageId: turn.assistantID, accessLevel: .askBeforeChanges,
                isProjectless: isProjectless, homeDirectory: project,
                services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: project)))
            let assistantID = try #require(turn.assistantID)
            let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(),
                presenter: presenter, assistantID: assistantID, sessionID: owner.sessionID, projectRoot: root,
                agentMode: agentMode, accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
            let result = try await DirectTurnService.run(messages: prepared.messages, model: "oag09-fixture-model",
                nativeTools: nativeTools, transport: transport, tools: runtime, sessionID: owner.sessionID,
                phases: phases, turn: turn, historyCapture: prepared.capture) { event in
                    probe?.events.withLock { $0.append(event) }
                    await MainActor.run {
                        if case .finished = event { return }
                        guard phases.receive(event, for: turn) else { return }
                        // Same actual UI argument rendering and per-ID tool
                        // result replacement, rather than fabricated raw JSON cards.
                        switch event {
                        case .toolStarted(let tool, let arguments, let callID):
                            let args = TurnArtifactsLogic.timelineArguments(tool: tool, arguments: arguments,
                                projectRoot: root)
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) {
                                $0.parts.append(.toolCall(name: tool, args: args, result: nil, callID: callID))
                            }
                        case .toolFinished(_, let callID, let result):
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) { message in
                                message.parts = message.parts.map { part in
                                    guard case .toolCall(let name, let args, _, let id) = part, id == callID else { return part }
                                    return .toolCall(name: name, args: args, result: result, callID: id)
                                }
                            }
                        case .text(let text):
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) { $0.content = text }
                        default: break
                        }
                    }
                }
            #expect(presenter.count == 0)
            return result
        }

        func finish(_ turn: TurnPhaseCenter.Turn, prepared: PreparedOrdinaryDirectHistory,
                    final: String) throws -> OrdinaryStoredHistorySnapshot {
            let delivered = store.deliverTerminalAssistantReply(for: turn, phases: phases, ordinaryTerminal: .completed,
                finish: { self.phases.move(to: .finished, for: $0) }, fill: { $0.content = final })
            #expect(delivered)
            let saved = try snapshot(prepared)
            store.unbindOrdinaryWirePresentation(prepared.binding)
            return saved
        }
    }

    func sseTool(_ id: String, path: String = "snapshots") throws -> String {
        let object: [String: Any] = ["choices": [["index": 0, "delta": ["tool_calls": [
            ["index": 0, "id": id, "type": "function", "function": [
                "name": "list_dir", "arguments": NativeToolCall.jsonArguments(["path": path])
            ]]
        ]]]]]
        let bytes = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return "data: " + String(decoding: bytes, as: UTF8.self) + "\n\n"
            + #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#
            + "\n\ndata: [DONE]\n\n"
    }

    func sseFinal(_ text: String) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": text],
            "finish_reason": "stop"]]], options: [.sortedKeys])
        return "data: " + String(decoding: bytes, as: UTF8.self) + "\n\ndata: [DONE]\n\n"
    }

    func messages(_ body: Data) throws -> [JSONValue] {
        try #require(JSONValue.parsedIfJSON(body)?["messages"]?.arrayValue)
    }

    func wirePrefix(_ prepared: PreparedOrdinaryDirectHistory) throws -> [JSONValue] {
        try #require(DirectChatClient.requestBody(model: "", messages: prepared.messages)["messages"]?.arrayValue)
    }

    func nativeResults(_ turn: OrdinaryWireHistory.Turn) -> [OrdinaryWireHistory.Result] {
        turn.events.flatMap {
            if case .native(let batch) = $0.event { return batch.results }
            return []
        }
    }

    /// Match each stored digest-only physical receipt to its original raw
    /// typed call and native result. Reopened receipt equality is checked
    /// independently from the provider-facing historical projection.
    func physicalReceipts(_ turn: OrdinaryWireHistory.Turn) throws -> [String: OrdinaryPhysicalReadReceipt] {
        var receipts: [String: OrdinaryPhysicalReadReceipt] = [:]
        for entry in turn.events {
            guard case .native(let batch) = entry.event else { continue }
            #expect(batch.wireWasAppended)
            for result in batch.results {
                guard let receipt = result.physicalRead else { continue }
                let calls = batch.calls.filter { $0.id == result.callID }
                try #require(calls.count == 1)
                #expect(result.kind == .observed)
                #expect(receipt.matches(call: calls[0].nativeCall, returnedText: result.wireText))
                #expect(!receipt.matches(call: calls[0].nativeCall, returnedText: "synthetic mismatched bytes"))
                #expect(receipts.updateValue(receipt, forKey: result.callID) == nil)
            }
        }
        return receipts
    }

    @Test("Projectless status, repeated status and three continues preserve five real saved pairs without discovery")
    func projectlessFiveTurnConversationWithoutDiscovery() async throws {
        let f = try Fixture(isProjectless: true, seedPairs: 0)
        defer { f.cleanup() }
        #expect(f.owner.storedProjectID == ChatSession.standaloneProjectKey && f.owner.storedDirectory.isEmpty)
        let prompts = ["status", "status", "продолжай", "продолжай", "продолжай"]
        let answers = ["Which task do you mean?", "No task has been specified.",
                       "Please identify the task to continue.", "I still need the task details.",
                       "Tell me the task to resume."]
        var expectedRoles: [String] = [], expectedTexts: [String] = [], expectedIDs: [String] = []
        var attempts = Set<UUID>()
        var totalRequests = 0
        for (index, prompt) in prompts.enumerated() {
            // Use the genuine conversation-first harness, not a test-authored
            // system prompt. The transport is intercepted before any network.
            let instruction = TurnDelivery.build(
                route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil,
                                         model: "oag09-fixture-model"),
                userRules: "SYNTHETIC_OWNER_RULE", projectRoot: f.project.path, isProject: false,
                agentMode: .plan, contextLimitTokens: 1_000_000, homeDirectory: f.project,
                message: prompt, previousRequest: index > 0 ? prompts[index - 1] : nil, contextMode: .normal)
            #expect(instruction.text.contains("Do not enumerate directories, run commands, or test access merely to start a conversation"))
            #expect(!instruction.text.contains("Concrete example (list cwd):"))
            #expect(!instruction.text.contains("cwd: " + f.project.path))
            let schemas = try #require(instruction.contract.nativeTools(supported: true))
            #expect(schemas.contains { $0.name == "list_dir" }) // tool retained for genuinely explicit future work
            let id = "projectless-" + String(index)
            let (turn, prepared) = try await f.prepare(id: id, text: prompt, system: instruction.text)
            let (host, session, transport, fallback) = f.makeTransport(prepared: prepared,
                steps: [.response(try sseFinal(answers[index]))])
            defer { session.invalidateAndCancel(); Wire.remove(host) }
            let probe = RuntimeProbe()
            let completion = try await f.run(turn, prepared: prepared, transport: transport,
                                             agentMode: .plan, nativeTools: schemas, probe: probe)
            #expect(completion == .finalAnswer)
            let bodies = Wire.bodies(host)
            try #require(bodies.count == 1)
            totalRequests += bodies.count
            #expect(fallback.attempts.withLock { $0 } == 0)
            let actualBody = try #require(JSONValue.parsedIfJSON(bodies[0]))
            #expect(actualBody["model"]?.stringValue == "oag09-fixture-model")
            let actualTools = try #require(actualBody["tools"]?.arrayValue)
            #expect(actualTools.compactMap { $0["function"]?["name"]?.stringValue } == schemas.map(\.name))
            let actualMessages = try messages(bodies[0])
            #expect(actualMessages == (try wirePrefix(prepared)))
            #expect(actualMessages.first?["role"]?.stringValue == "system")
            #expect(actualMessages.first?["content"]?.stringValue == instruction.text)
            #expect(actualMessages.count == expectedTexts.count + 2)
            #expect(actualMessages.dropFirst().compactMap { $0["role"]?.stringValue } == expectedRoles + ["user"])
            #expect(actualMessages.dropFirst().compactMap { $0["content"]?.stringValue } == expectedTexts + [prompt])
            #expect(!actualMessages.contains { $0["tool_calls"] != nil || $0["tool_call_id"] != nil })
            let events = probe.events.withLock { $0 }
            #expect(events.filter { $0 == .requestStarted }.count == 1)
            #expect(events.contains(.text(answers[index])))
            #expect(events.contains(.finished(finishReason: "stop")))
            #expect(!events.contains { event in
                switch event { case .toolStarted, .toolFinished: return true; default: return false }
            })
            #expect(f.reads.paths.withLock { $0.isEmpty })
            let saved = try f.finish(turn, prepared: prepared, final: answers[index])
            expectedRoles += ["user", "assistant"]
            expectedTexts += [prompt, answers[index]]
            expectedIDs += ["u-" + id, "a-" + id]
            #expect(saved.entries.map(\.record.id) == expectedIDs)
            #expect(saved.entries.map(\.record.role) == expectedRoles)
            #expect(saved.entries.map(\.record.content) == expectedTexts)
            #expect(saved.entries.allSatisfy { $0.record.isFinished })
            #expect(saved.rejectedRecordedTurns.isEmpty)
            #expect(saved.recordedTurns.count == index + 1 && saved.recordedTurns.allSatisfy { $0.isCurrent && $0.turn.state == .completed })
            let ledger = try #require(saved.recordedTurns.last)
            #expect(ledger.turn.owner.userID == "u-" + id && ledger.turn.owner.assistantID == "a-" + id)
            let unique = attempts.insert(ledger.turn.owner.attemptID)
            #expect(unique.inserted)
            try #require(ledger.turn.events.count == 2)
            guard case .user(let human) = ledger.turn.events[0].event,
                  case .assistant(let assistant) = ledger.turn.events[1].event else {
                Issue.record("Expected only the exact human and assistant events")
                return
            }
            #expect(human.text == prompt && assistant.text == answers[index])
            #expect(f.phases.phase(for: f.owner.sessionID) == .finished)
        }
        #expect(totalRequests == 5 && attempts.count == 5 && expectedIDs.count == 10)
        #expect(expectedTexts.last?.isEmpty == false && f.reads.paths.withLock { $0.isEmpty })
    }

    @Test("Real full prepared history, cached within-turn read, explicit fresh read, Stop, reopen and fresh new wire")
    func fullLocalChronologyThroughRealHTTP() async throws {
        let f = try Fixture()
        defer { f.cleanup() }

        let (firstTurn, first) = try await f.prepare(id: "first", text: "List synthetic snapshots")
        #expect(first.messages.count == 132)
        #expect(first.messages[1].content == "old-q-0")
        #expect(first.messages[130].content == "old-r-64")
        let (host1, session1, transport1, fallback1) = f.makeTransport(prepared: first, steps: [
            .response(try sseTool("first-read")), .response(try sseTool("same-turn-repeat")),
            .response(try sseFinal("FIRST_FINAL"))])
        defer { session1.invalidateAndCancel(); Wire.remove(host1) }
        let initialResult = try await f.run(firstTurn, prepared: first, transport: transport1)
        #expect(initialResult == .finalAnswer)
        let firstSnapshot = try f.finish(firstTurn, prepared: first, final: "FIRST_FINAL")
        let firstLedger = try #require(firstSnapshot.recordedTurns.last)
        #expect(firstLedger.isCurrent)
        let firstReceipts = try physicalReceipts(firstLedger.turn)
        #expect(Set(firstReceipts.keys) == ["first-read"])
        let firstResults = nativeResults(firstLedger.turn)
        #expect(firstResults.map(\.kind) == [.observed, .cachedReplay])
        #expect(firstResults.map { $0.physicalRead != nil } == [true, false])
        #expect(firstResults.first?.wireText == "one.fixture")
        #expect(f.reads.paths.withLock { $0.count } == 1)
        let firstBodies = Wire.bodies(host1)
        try #require(firstBodies.count == 3)
        let original = try messages(firstBodies[0])
        let afterFirst = try messages(firstBodies[1])
        let afterRepeat = try messages(firstBodies[2])
        #expect(original == (try wirePrefix(first)))
        #expect(Array(afterFirst.prefix(original.count)) == original)
        #expect(afterFirst.count == original.count + 2)
        #expect(afterFirst.last?["tool_call_id"]?.stringValue == "first-read")
        #expect(afterFirst.last?["content"]?.stringValue == "one.fixture")
        #expect(Array(afterRepeat.prefix(afterFirst.count)) == afterFirst)
        #expect(afterRepeat.last?["tool_call_id"]?.stringValue == "same-turn-repeat")
        #expect(afterRepeat.last?["content"]?.stringValue?.contains("cached result returned") == true)
        #expect(fallback1.attempts.withLock { $0 } == 0)

        // Explicit independent human request, after actual disk change. It
        // must not reuse the previous turn's stale listing.
        try f.append("two.fixture")
        let (stoppedTurn, stopped) = try await f.prepare(id: "stop", text: "Read the directory again now")
        let (host2, session2, transport2, fallback2) = f.makeTransport(prepared: stopped,
            steps: [.response(try sseTool("stopped-read")), .hold])
        defer { session2.invalidateAndCancel(); Wire.remove(host2) }
        let stoppedTask = Task { try await f.run(stoppedTurn, prepared: stopped, transport: transport2) }
        defer { stoppedTask.cancel() }
        for _ in 0..<200 {
            if Wire.bodies(host2).count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let stoppedBodies = Wire.bodies(host2)
        try #require(stoppedBodies.count == 2)
        let secondStart = try messages(stoppedBodies[0])
        // Full native persisted predecessor is exact, not its visible card
        // or an archive standing in for a verified native result.
        #expect(Array(secondStart.prefix(afterRepeat.count)) == afterRepeat)
        #expect(secondStart.count == afterRepeat.count + 2)
        #expect(secondStart.suffix(2).map { $0["content"]?.stringValue } == ["FIRST_FINAL", "Read the directory again now"])
        let stoppedOutput = try messages(stoppedBodies[1])
        #expect(Array(stoppedOutput.prefix(secondStart.count)) == secondStart)
        #expect(stoppedOutput.last?["content"]?.stringValue == "one.fixture\ntwo.fixture")
        #expect(stoppedOutput.last?["tool_call_id"]?.stringValue == "stopped-read")
        #expect(f.reads.paths.withLock { $0.count } == 2)
        // Real Stop while the next physical HTTP response is pending.
        _ = f.store.stopAssistantReply(for: stoppedTurn, phases: f.phases, streamingText: "",
            placeholder: "STOPPED_BY_USER", finish: { f.phases.move(to: .cancelled, for: $0) })
        #expect(f.phases.phase(for: f.owner.sessionID) == .cancelled)
        stoppedTask.cancel()
        await #expect(throws: (any Error).self) { try await stoppedTask.value }
        let cancelled = try f.snapshot(stopped)
        let stoppedRow = try #require(cancelled.recordedTurns.last)
        #expect(stoppedRow.turn.state == .interrupted)
        #expect(stoppedRow.isCurrent)
        let stoppedReceipts = try physicalReceipts(stoppedRow.turn)
        #expect(Set(stoppedReceipts.keys) == ["stopped-read"])
        let stoppedPresentation = try #require(cancelled.entries.last?.record)
        #expect(stoppedPresentation.isFinished)
        #expect(MessageMetadataCodec.decode(stoppedPresentation.metadata).wasInterrupted)
        #expect(nativeResults(stoppedRow.turn).first?.wireText == "one.fixture\ntwo.fixture")
        #expect(nativeResults(stoppedRow.turn).first?.physicalRead != nil)
        #expect(fallback2.attempts.withLock { $0 } == 0)
        f.store.unbindOrdinaryWirePresentation(stopped.binding)

        // Reopen only the fixture file; discarded runtime and new explicit
        // human request cannot inherit a previous physical read's cache.
        f.reopen()
        try f.append("three.fixture")
        let (thirdTurn, third) = try await f.prepare(id: "third", text: "List the updated directory again")
        let (host3, session3, transport3, fallback3) = f.makeTransport(prepared: third,
            steps: [.response(try sseTool("after-reopen-read")), .response(try sseFinal("THIRD_FINAL"))])
        defer { session3.invalidateAndCancel(); Wire.remove(host3) }
        let thirdResult = try await f.run(thirdTurn, prepared: third, transport: transport3)
        #expect(thirdResult == .finalAnswer)
        let thirdSnapshot = try f.finish(thirdTurn, prepared: third, final: "THIRD_FINAL")
        let thirdBodies = Wire.bodies(host3)
        try #require(thirdBodies.count == 2)
        let reopenedStart = try messages(thirdBodies[0])
        let reopenedResult = try messages(thirdBodies[1])
        #expect(reopenedStart == (try wirePrefix(third)))
        #expect(reopenedStart.first?["content"]?.stringValue == "SYNTHETIC_FIXED_SYSTEM")
        // The entire completed native predecessor and next actual human
        // row remain byte-equivalent after reopen. The interrupted tool
        // belongs to the historical archive, not a reusable tool-role pair.
        #expect(Array(reopenedStart.prefix(secondStart.count)) == secondStart)
        let stoppedHistory = reopenedStart.dropFirst(secondStart.count).dropLast()
        #expect(stoppedHistory.contains { $0["role"]?.stringValue == "assistant"
            && $0["content"]?.stringValue == "STOPPED_BY_USER" })
        #expect(stoppedHistory.contains { value in
            guard value["role"]?.stringValue == "user", let text = value["content"]?.stringValue else { return false }
            return text.hasPrefix("[myCoder host record:") && text.contains("stopped-read") && text.contains("two.fixture")
        })
        #expect(!reopenedStart.contains { $0["tool_call_id"]?.stringValue == "stopped-read" })
        #expect(!reopenedStart.contains { row in
            row["tool_calls"]?.arrayValue?.contains { $0["id"]?.stringValue == "stopped-read" } == true
        })
        #expect(reopenedStart.contains { $0["content"]?.stringValue == "old-q-0" })
        #expect(reopenedStart.contains { $0["content"]?.stringValue?.contains("two.fixture") == true })
        #expect(!reopenedStart.contains { $0["content"]?.stringValue?.contains("physicalRead") == true })
        #expect(!reopenedStart.contains { $0["content"]?.stringValue?.contains("FOREIGN_CHAT_NEVER_ON_WIRE") == true })
        #expect(reopenedStart.last?["content"]?.stringValue == "List the updated directory again")
        #expect(Array(reopenedResult.prefix(reopenedStart.count)) == reopenedStart)
        #expect(reopenedResult.count == reopenedStart.count + 2)
        #expect(reopenedResult.last?["content"]?.stringValue == "one.fixture\nthree.fixture\ntwo.fixture")
        #expect(reopenedResult.last?["tool_call_id"]?.stringValue == "after-reopen-read")
        #expect(f.reads.paths.withLock { $0 } == Array(repeating: f.project.path + "/snapshots", count: 3))
        #expect(fallback3.attempts.withLock { $0 } == 0)
        #expect(thirdSnapshot.recordedTurns.map { $0.turn.state } == [.completed, .interrupted, .completed])
        for (before, expectedReceipts) in [(firstLedger, firstReceipts), (stoppedRow, stoppedReceipts)] {
            let reopened = try #require(thirdSnapshot.recordedTurns.first {
                $0.turn.owner.attemptID == before.turn.owner.attemptID
            })
            #expect(reopened.isCurrent)
            #expect(reopened.userRowID == before.userRowID)
            #expect(reopened.assistantRowID == before.assistantRowID)
            #expect(reopened.revision == before.revision)
            #expect(reopened.bodyRevision == before.bodyRevision)
            #expect(reopened.turn.state == before.turn.state)
            let reopenedReceipts = try physicalReceipts(reopened.turn)
            #expect(reopenedReceipts == expectedReceipts)
        }
        let freshLedger = try #require(thirdSnapshot.recordedTurns.last)
        let freshReceipts = try physicalReceipts(freshLedger.turn)
        #expect(Set(freshReceipts.keys) == ["after-reopen-read"])
        #expect(freshReceipts["after-reopen-read"] != firstReceipts["first-read"])
        #expect(freshReceipts["after-reopen-read"] != stoppedReceipts["stopped-read"])
    }
}
