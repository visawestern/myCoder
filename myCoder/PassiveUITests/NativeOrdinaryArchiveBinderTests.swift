#if DEBUG
import AppKit
import Foundation
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderServices
@testable import MyCoderUI

/// Calls the identical native UI-owned installation helper with actual prepared
/// H05 rows and synthetic transport. No real account, visible window, model
/// invocation, shell or actual user settings. This is a helper integration,
/// not a mounted composer/send button acceptance.
@MainActor
@Suite("Native ordinary archive binding", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_NATIVE_ORDINARY_ARCHIVE"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeOrdinaryArchiveBinderTests {
    private let provider = "native-archive-synthetic-provider"
    private let model = "native-archive-synthetic-model"
    private let system = "SYNTHETIC_ARCHIVE_SYSTEM"
    private let summary = "Synthetic earlier requests and outcomes; continue the latest question."

    private struct Response: Sendable {
        let status: Int
        let contentType: String
        let bytes: Data
    }

    private struct Script: Sendable {
        var responses: [Response]
        var requests: [Data] = []
    }

    /// Per-session URLProtocol blocks every unregistered URL before networking.
    private final class Wire: URLProtocol {
        static let scripts = Mutex<[String: Script]>([:])

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        private func body() -> Data {
            if let data = request.httpBody { return data }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            let capacity = 4096
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: capacity)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: capacity)
                guard count > 0 else { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            return bytes
        }

        override func startLoading() {
            guard let url = request.url, request.httpMethod == "POST",
                  url.path == "/v1/chat/completions", let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            let bytes = body()
            let response = Self.scripts.withLock { scripts -> Response? in
                guard var entry = scripts[host] else { return nil }
                entry.requests.append(bytes)
                let next = entry.responses.isEmpty ? nil : entry.responses.removeFirst()
                scripts[host] = entry
                return next
            }
            guard let response, let http = HTTPURLResponse(url: url, statusCode: response.status,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": response.contentType]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: response.bytes)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    /// Strict synthetic completion only; no generic fallback or networking.
    private final class SummaryTransport: DirectChatTransport, Sendable {
        let postBodies = Mutex<[Data]>([])
        let postURLs = Mutex<[String]>([])
        let reply: Data
        let expectedURL: String

        init(reply: Data, expectedURL: String) {
            self.reply = reply
            self.expectedURL = expectedURL
        }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            postURLs.withLock { $0.append(url) }
            postBodies.withLock { $0.append(body) }
            guard url == expectedURL else { return nil }
            return (200, reply)
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    private final class PhysicalTransport: ChatTransport, @unchecked Sendable {
        let target: RotationTarget
        let wire: URLSession
        let summary: SummaryTransport
        let ordinary: OrdinaryDirectCompactionSession
        let authorize: DirectRequestDispatch.Authorization

        init(target: RotationTarget, wire: URLSession, summary: SummaryTransport,
             ordinary: OrdinaryDirectCompactionSession,
             authorize: @escaping DirectRequestDispatch.Authorization) {
            self.target = target
            self.wire = wire
            self.summary = summary
            self.ordinary = ordinary
            self.authorize = authorize
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            var attempt = DirectTransportAttempt(baseURL: target.baseURL, apiKey: nil,
                providerID: target.providerID, model: request.model, parameters: .init(maxTokens: 64),
                session: wire, quotaGate: nil, fallbackTransport: summary, silenceClock: .live)
            attempt.ordinaryCompaction = ordinary
            attempt.authorizeDispatch = authorize
            attempt.diagnostics = .init(isEnabled: { false }, log: { _ in })
            return DirectTransportAttempt.events { sink in try await attempt.send(request, to: sink) }
        }
    }

    private struct Turn {
        let admission: DirectOpenAIHistoryAdmission
        let prepared: PreparedOrdinaryDirectHistory
        let phase: TurnPhaseCenter.Turn
    }

    @Test("Ordinary UI helper archives and reapplies actual H05 wire; other captured modes cannot obtain it")
    func exactOrdinaryBinderAndModeExclusion() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("native-ordinary-archive")
        defer { defaults.removeDomain() }
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("ordinary-native-archive-" + UUID().uuidString, isDirectory: true)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db))
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment,
                             uiServices: uiServices)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL
                == FileManager.default.temporaryDirectory.standardizedFileURL)
        defer {
            if FileManager.default.fileExists(atPath: registry.path) {
                try? FileManager.default.removeItem(at: registry) // exact synthetic registry only
            }
        }
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { settings in
            settings.indexRepositories = false
            settings.indexNewFolders = false
        }
        let chat = ChatSession(id: "native-archive-" + UUID().uuidString, title: "Synthetic archive",
                               directory: "", contextModeRaw: ContextMode.normal.rawValue)
        try db.insertSession(id: chat.id, projectId: ChatSession.standaloneProjectKey,
                             title: chat.title, directory: chat.directory)
        for index in 0..<65 {
            try db.insertMessage(id: "old-u-\(index)", sessionId: chat.id, role: "user",
                                 content: "old-q-\(index)", isFinished: true)
            try db.insertMessage(id: "old-a-\(index)", sessionId: chat.id, role: "assistant",
                                 content: "old-r-\(index)", isFinished: true)
        }
        state.sessions = [chat]
        state.selectedSession = chat
        let host = "native-archive-" + UUID().uuidString.lowercased() + ".invalid"
        let target = RotationTarget(providerID: provider, baseURL: "http://" + host + "/v1",
                                    apiKey: nil, model: model)
        state.customProviders = [.init(id: provider, name: "Synthetic archive provider",
            type: .openAI, baseURL: target.baseURL, models: [model], requiresAPIKey: false)]
        state.selectedProviderID = provider
        state.selectedModel = model
        state.modelRoutingConfiguration = .init(mode: .single)
        try #require(state.effectiveContextMode == .normal && !state.serverConnected)
        let phases = environment.turnPhases
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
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
        defer {
            wire.invalidateAndCancel()
            Wire.scripts.withLock { _ = $0.removeValue(forKey: host) }
        }

        let summaryReply = try JSONSerialization.data(withJSONObject: ["choices": [[
            "message": ["role": "assistant", "content": summary],
            "finish_reason": "stop"]]], options: [.sortedKeys])
        let summaryTransport = SummaryTransport(reply: summaryReply,
            expectedURL: "http://" + host + "/v1/chat/completions")
        let rejection = #"{"error":{"type":"invalid_request_error","param":"messages","code":"context_length_exceeded","message":"Synthetic context overflow"}}"#
        let refused = Response(status: 400, contentType: "application/json", bytes: Data(rejection.utf8))
        let firstAnswer = "First synthetic answer."
        let secondAnswer = "Second synthetic answer."
        let firstResponse = try sse(firstAnswer)
        let secondResponse = try sse(secondAnswer)
        Wire.scripts.withLock { $0[host] = .init(responses: [refused, firstResponse, secondResponse]) }

        let first = try await prepare("first", text: "First precise new question", chat: chat,
                                      bridge: bridge, store: store, phases: phases)
        let fullFirst = try messages(first.prepared)
        try #require(fullFirst.count == 132)
        let fence = ChatPanelView.captureOrdinaryRecoveryUIFence(state: state)
        for admission: DirectOpenAIHistoryAdmission in [.pointContext, .orchestrator, .routed] {
            #expect(ChatPanelView.installedOrdinaryCompactionSession(admission: admission,
                prepared: first.prepared, fence: fence, phases: phases,
                appState: state, messageStore: store) == nil)
        }
        #expect(ChatPanelView.installedOrdinaryCompactionSession(admission: first.admission,
            prepared: nil, fence: fence, phases: phases, appState: state, messageStore: store) == nil)
        try await rejectForeignBindings(first, state: state, store: store, bridge: bridge,
                                        phases: phases, fence: fence, environment: environment)
        try await run(first, answer: firstAnswer, state: state, store: store, phases: phases,
                      target: target, wire: wire, summaryTransport: summaryTransport)
        let firstBodies = Wire.scripts.withLock { $0[host]?.requests ?? [] }
        try #require(firstBodies.count == 2)
        #expect(try messages(firstBodies[0]) == fullFirst)
        let compact = try messages(firstBodies[1])
        #expect(compact.count < fullFirst.count)
        #expect(compact.first == fullFirst.first && compact.last == fullFirst.last)
        #expect(compact.dropFirst().first?["content"]?.stringValue?.contains(summary) == true)
        #expect(summaryTransport.postURLs.withLock { $0 } == ["http://" + host + "/v1/chat/completions"])
        let summaryBody = try #require(summaryTransport.postBodies.withLock { $0.first })
        let summaryJSON = try #require(JSONValue.parsedIfJSON(summaryBody))
        #expect(summaryJSON["tools"] == nil && summaryJSON["stream"]?.boolValue == false)

        // Fresh H05 turn and a new actual UI-installed session, not its retained in-memory projection.
        let second = try await prepare("second", text: "Second precise new question", chat: chat,
                                       bridge: bridge, store: store, phases: phases)
        #expect(try messages(second.prepared).count == 134)
        try await run(second, answer: secondAnswer, state: state, store: store, phases: phases,
                      target: target, wire: wire, summaryTransport: summaryTransport)
        let secondBodies = Wire.scripts.withLock { $0[host]?.requests ?? [] }
        try #require(secondBodies.count == 3)
        let reused = try messages(secondBodies[2])
        #expect(Array(reused.prefix(compact.count)) == compact)
        #expect(reused.count == compact.count + 2)
        #expect(reused.dropLast().last?["content"]?.stringValue == firstAnswer)
        #expect(reused.last?["content"]?.stringValue == "Second precise new question")
        #expect(summaryTransport.postBodies.withLock { $0.count } == 1)
        let raw = try db.getMessagesBySession(sessionId: chat.id)
        #expect(raw.count == 134)
        #expect(raw.prefix(130).map(\.content) == (0..<65).flatMap { ["old-q-\($0)", "old-r-\($0)"] })
        #expect(db.startupReadReceipt == generation && !state.serverConnected)

        // An accepted reusable archive exists. A stale UI recovery visit must
        // not send the raw request, archived request, or another summary.
        let stale = try await prepare("stale", text: "Third precise new question", chat: chat,
                                      bridge: bridge, store: store, phases: phases)
        let staleFence = ChatPanelView.captureOrdinaryRecoveryUIFence(state: state)
        state.providerCatalogRevision += 1
        do {
            try await run(stale, answer: "Must not be sent", state: state, store: store, phases: phases,
                          target: target, wire: wire, summaryTransport: summaryTransport, fence: staleFence)
            Issue.record("An old provider-catalog visit was allowed to reuse an ordinary archive")
        } catch {
            #expect(error is DirectRouteInvalidated)
        }
        #expect(Wire.scripts.withLock { $0[host]?.requests.count } == 3)
        #expect(summaryTransport.postBodies.withLock { $0.count } == 1)
        store.unbindOrdinaryWirePresentation(stale.prepared.binding)
    }

    @Test("A reopened exact-ID synthetic database refuses the old prepared helper without any foreign row write")
    func reopenedDatabaseDoesNotReceiveRefusalBody() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previousLanguage }
        let defaults = TestDefaults("native-ordinary-archive-reset")
        defer { defaults.removeDomain() }
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let generation = try #require(db.startupReadReceipt)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("native-ordinary-archive-reset-" + UUID().uuidString, isDirectory: true)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db))
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment,
                             uiServices: uiServices)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL
                == FileManager.default.temporaryDirectory.standardizedFileURL)
        defer {
            if FileManager.default.fileExists(atPath: registry.path) {
                try? FileManager.default.removeItem(at: registry) // synthetic exact registry only
            }
        }
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { settings in
            settings.indexRepositories = false
            settings.indexNewFolders = false
        }
        let chat = ChatSession(id: "native-reopen-" + UUID().uuidString, title: "Synthetic reset",
                               directory: "", contextModeRaw: ContextMode.normal.rawValue)
        try db.insertSession(id: chat.id, projectId: ChatSession.standaloneProjectKey,
                             title: chat.title, directory: chat.directory)
        state.sessions = [chat]
        state.selectedSession = chat
        let phases = environment.turnPhases
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        let stale = try await prepare("reopened", text: "Original user", chat: chat,
                                      bridge: bridge, store: store, phases: phases)
        let fence = ChatPanelView.captureOrdinaryRecoveryUIFence(state: state)
        try #require(ChatPanelView.installedOrdinaryCompactionSession(admission: stale.admission,
            prepared: stale.prepared, fence: fence, phases: phases,
            appState: state, messageStore: store) != nil)

        // Reopen only this private :memory: database, on the identical manager
        // and bridge. Recreate the same logical IDs with unrelated contents.
        db.disconnectForReset()
        db.reopenAfterReset()
        let reopenedGeneration = try #require(db.startupReadReceipt)
        try #require(reopenedGeneration != generation && db.isInMemory)
        try db.insertSession(id: chat.id, projectId: ChatSession.standaloneProjectKey,
                             title: "Reopened synthetic", directory: chat.directory)
        try db.insertMessage(id: "native-u-reopened", sessionId: chat.id, role: "user",
                             content: "NEW_DATABASE_HUMAN_SENTINEL", isFinished: true)
        try db.insertMessage(id: "native-a-reopened", sessionId: chat.id, role: "assistant",
                             content: "NEW_DATABASE_ASSISTANT_SENTINEL", isFinished: true)
        let before = try db.getMessagesBySession(sessionId: chat.id)
        try #require(before.count == 2)
        #expect(ChatPanelView.installedOrdinaryCompactionSession(admission: stale.admission,
            prepared: stale.prepared, fence: fence, phases: phases,
            appState: state, messageStore: store) == nil)
        let reason = "Synthetic old preparation refusal"
        ChatPanelView.retireOrdinaryPreparationRefusal(admission: stale.admission,
            prepared: stale.prepared, turn: stale.phase, phases: phases,
            appState: state, messageStore: store, reason: reason)
        #expect(!phases.isActive(stale.phase))
        #expect(phases.phase(for: chat.id) == .failed(reason: reason))
        #expect(!store.hasOrdinaryWirePresentation(stale.prepared.binding))
        let after = try db.getMessagesBySession(sessionId: chat.id)
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.map(\.role) == before.map(\.role))
        #expect(after.map(\.content) == before.map(\.content))
        #expect(after.map(\.isFinished) == before.map(\.isFinished))
        #expect(after.map(\.createdAt) == before.map(\.createdAt))
        #expect(db.startupReadReceipt == reopenedGeneration)
    }

    /// - Input: a correctly prepared ordinary request and a synthetic UI environment.
    /// - Output: denial of every mismatched binding before any transport construction.
    /// - What: exact owner, phase, store and typed source are checked by the actual helper.
    /// - Dependencies: production UI helper and its source admission receipt.
    private func rejectForeignBindings(_ turn: Turn, state: AppState, store: MessageStore,
                                       bridge: DatabaseBridge, phases: TurnPhaseCenter,
                                       fence: ChatPanelView.OrdinaryRecoveryUIFence,
                                       environment: AppEnvironment) async throws {
        let user = "native-u-first"
        let text = "First precise new question"
        let foreignNotices: [OrdinaryStoredHistoryProjection.ExpectedNotice] = [
            .init(rowID: "foreign", content: "not admitted")
        ]
        let changedInputs: [OrdinaryDirectHistoryInput] = [
            .init(userID: "not-" + user, directory: "", rawAuthoredText: text, knownNotices: []),
            .init(userID: user, directory: "/not-this-owner", rawAuthoredText: text, knownNotices: []),
            .init(userID: user, directory: "", rawAuthoredText: text + "!", knownNotices: []),
            .init(userID: user, directory: "", rawAuthoredText: text, knownNotices: foreignNotices)
        ]
        for input in changedInputs {
            #expect(ChatPanelView.installedOrdinaryCompactionSession(admission: .ordinary(input),
                prepared: turn.prepared, fence: fence, phases: phases,
                appState: state, messageStore: store) == nil)
        }
        let otherPhaseCenter = TurnPhaseCenter()
        #expect(ChatPanelView.installedOrdinaryCompactionSession(admission: turn.admission,
            prepared: turn.prepared, fence: fence, phases: otherPhaseCenter,
            appState: state, messageStore: store) == nil)
        let otherStore = MessageStore(bridge: bridge, historyTurnPhases: phases,
                                      initialRenderAppearance: (.black, true))
        #expect(ChatPanelView.installedOrdinaryCompactionSession(admission: turn.admission,
            prepared: turn.prepared, fence: fence, phases: phases,
            appState: state, messageStore: otherStore) == nil)

        // Same phase/environment, foreign AppState bridge. All data remains synthetic.
        let foreignDefaults = TestDefaults("foreign-ordinary-archive")
        defer { foreignDefaults.removeDomain() }
        let foreignDB = DatabaseManager.createInMemory()
        try #require(foreignDB.isInMemory)
        let foreignBridge = DatabaseBridge(db: foreignDB, projectHomeDirectory: bridge.projectHomeDirectory)
        let foreignUIServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let foreignState = AppState(defaults: foreignDefaults, databaseBridge: foreignBridge,
                                    environment: environment, uiServices: foreignUIServices)
        let registry = foreignState.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL
                == FileManager.default.temporaryDirectory.standardizedFileURL)
        defer {
            if FileManager.default.fileExists(atPath: registry.path) {
                try? FileManager.default.removeItem(at: registry) // synthetic exact registry only
            }
        }
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: foreignState)
        try #require(foreignState.environment.turnPhases === phases
            && foreignState.databaseBridge !== bridge)
        #expect(ChatPanelView.installedOrdinaryCompactionSession(admission: turn.admission,
            prepared: turn.prepared, fence: fence, phases: phases,
            appState: foreignState, messageStore: store) == nil)
        try turn.prepared.admitDispatch(store: store, phases: phases)
    }

    /// - Input: fixed synthetic role/content pair and actual owner-scoped store.
    /// - Output: real H05 prepared history, captured mode and active phase.
    /// - What: no display-only substitute or manual prepared-history fabrication.
    /// - Dependencies: OrdinaryDirectHistorySendService.
    private func prepare(_ id: String, text: String, chat: ChatSession, bridge: DatabaseBridge,
                         store: MessageStore, phases: TurnPhaseCenter) async throws -> Turn {
        let userID = "native-u-" + id
        let assistantID = "native-a-" + id
        store.append(.init(id: userID, role: .user, content: text, isFinished: true), to: chat.id)
        let phase = phases.begin(sessionID: chat.id, assistantID: assistantID)
        store.append(.init(id: assistantID, role: .assistant, content: "", isStreaming: true), to: chat.id)
        let input = OrdinaryDirectHistoryInput(userID: userID, directory: chat.directory,
                                              rawAuthoredText: text, knownNotices: [])
        let prepared = try await OrdinaryDirectHistorySendService.prepare(input, turn: phase,
            modelText: text, directParts: [], system: system, dialect: .text,
            bridge: bridge, store: store, phases: phases)
        return .init(admission: .composer(mode: .normal, input: input), prepared: prepared, phase: phase)
    }

    /// - Input: current actual native-state admission and synthetic jailed transport.
    /// - Output: actual accepted history attempt and saved assistant terminal.
    /// - What: the production UI-owned session is the only compaction owner.
    /// - Dependencies: UI install helper, DirectTurnService and H05 exact capture.
    private func run(_ turn: Turn, answer: String, state: AppState, store: MessageStore,
                     phases: TurnPhaseCenter, target: RotationTarget, wire: URLSession,
                     summaryTransport: SummaryTransport,
                     fence: ChatPanelView.OrdinaryRecoveryUIFence? = nil) async throws {
        let currentFence = fence ?? ChatPanelView.captureOrdinaryRecoveryUIFence(state: state)
        let prepared = turn.prepared
        let phase = turn.phase
        let session = try #require(ChatPanelView.installedOrdinaryCompactionSession(admission: turn.admission,
            prepared: prepared, fence: currentFence, phases: phases, appState: state, messageStore: store))
        let transport = PhysicalTransport(target: target, wire: wire, summary: summaryTransport,
            ordinary: session, authorize: {
                try prepared.admitDispatch(store: store, phases: phases)
                try DirectRequestDispatch.validate(target, custom: state.customProviders,
                    local: LocalProviderLogic.load(defaults: state.defaults))
            })
        let result = try await DirectTurnService.run(messages: prepared.messages, model: model,
            transport: transport, sessionID: phase.sessionID, phases: phases, turn: phase,
            historyCapture: prepared.capture) { event in
                await MainActor.run {
                    if case .finished = event { return }
                    guard phases.receive(event, for: phase) else { return }
                    if case .text(let text) = event {
                        _ = store.updateLiveAssistantReply(for: phase, phases: phases) { $0.content = text }
                    }
                }
            }
        try #require(result == .finalAnswer)
        let delivered = store.deliverTerminalAssistantReply(for: phase, phases: phases,
            ordinaryTerminal: .completed, finish: { phases.move(to: .finished, for: $0) },
            fill: { $0.content = answer })
        try #require(delivered)
        store.unbindOrdinaryWirePresentation(prepared.binding)
    }

    /// - Input: fixed synthetic answer.
    /// - Output: complete valid event stream with one accepted terminal.
    /// - What: no guessed provider acceptance.
    /// - Dependencies: JSONSerialization.
    private func sse(_ text: String) throws -> Response {
        let json = try JSONSerialization.data(withJSONObject: ["choices": [[
            "delta": ["content": text], "finish_reason": "stop"]]], options: [.sortedKeys])
        let body = "data: " + String(decoding: json, as: UTF8.self) + "\n\ndata: [DONE]\n\n"
        return .init(status: 200, contentType: "text/event-stream", bytes: Data(body.utf8))
    }

    /// - Input: physically posted encoded request.
    /// - Output: exact parsed message sequence.
    /// - What: inspect wire bytes rather than UI state or fake flags.
    /// - Dependencies: JSONValue.
    private func messages(_ body: Data) throws -> [JSONValue] {
        try #require(JSONValue.parsedIfJSON(body)?["messages"]?.arrayValue)
    }

    /// - Input: real H05 prepared history.
    /// - Output: actual canonical wire message sequence.
    /// - What: compare exact full versus archived input.
    /// - Dependencies: DirectChatClient.
    private func messages(_ prepared: PreparedOrdinaryDirectHistory) throws -> [JSONValue] {
        try #require(DirectChatClient.requestBody(model: model, messages: prepared.messages)["messages"]?.arrayValue)
    }
}
#endif
