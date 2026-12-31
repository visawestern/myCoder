import Foundation
import Synchronization
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Actual API handler and physical OpenAI serializer. Never registers a global
/// URLProtocol, touches existing user settings, contacts the provider or runs tools.
@MainActor
@Suite("G-A6 actual API text-only physical wire", .serialized, .timeLimit(.minutes(1)))
struct HeadlessAPITaskGuidanceWireTests {
    private final class Wire: URLProtocol {
        static let requests = Mutex<[Data]>([])
        static let attempts = Mutex<Int>(0)
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        private func body() -> Data {
            if let bytes = request.httpBody { return bytes }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var result = Data()
            let capacity = 4096
            var buffer = [UInt8](repeating: 0, count: capacity)
            while true {
                let read = stream.read(&buffer, maxLength: capacity)
                if read == 0 { break }
                guard read > 0, result.count + read <= 524_288 else { return Data() }
                result.append(contentsOf: buffer.prefix(read))
            }
            return result
        }

        override func startLoading() {
            Self.attempts.withLock { $0 += 1 }
            guard let url = request.url, url.absoluteString == "http://127.0.0.1:1/v1/chat/completions",
                  request.httpMethod == "POST", request.value(forHTTPHeaderField: "Authorization") == nil else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            let content = body()
            Self.requests.withLock { $0.append(content) }
            let body = "data: " + #"{"choices":[{"delta":{"content":"Synthetic answer"},"finish_reason":"stop"}]}"#
                + "\n\ndata: [DONE]\n\n"
            guard let response = HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private struct DeniedFallback: DirectChatTransport {
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            Issue.record("Unexpected fallback from the synthetic physical SSE path")
            return nil
        }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            Issue.record("Unexpected fallback GET")
            return nil
        }
    }

    @MainActor private struct Fixture {
        let defaults: TestDefaults
        let home: URL
        let state: AppState
        let chat: ChatSession
        let foreign: ChatSession
        let model: String
        let wire: URLSession
        var bodies: [Data] { Wire.requests.withLock { $0 } }
        var attempts: Int { Wire.attempts.withLock { $0 } }
        var directIO: HeadlessAPIDirectIO {
            .init(session: wire, fallback: DeniedFallback(), diagnostics: .init(isEnabled: { false }, log: { _ in }))
        }

        func cleanup() {
            _ = state.environment.headlessTurns.stop(chat.id)
            wire.invalidateAndCancel()
            defaults.removeDomain()
            let registry = state.registryHomeDirectory
            if registry.lastPathComponent.hasPrefix("mycoder-test-home-"),
               registry.deletingLastPathComponent().standardizedFileURL == home.deletingLastPathComponent().standardizedFileURL {
                try? FileManager.default.removeItem(at: registry)
            }
            try? FileManager.default.removeItem(at: home)
        }
    }

    private func fixture() throws -> Fixture {
        try #require(TestRunDetector.isRunningTests)
        let defaults = TestDefaults("headless-api-guidance-wire")
        let home = FileManager.default.temporaryDirectory.standardizedFileURL
            .appendingPathComponent("mycoder-headless-api-guidance-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let database = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
            workspaceServices: WorkspaceSharedServices(database: database))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment,
                             uiServices: AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil }))))
        try #require(database.isInMemory && !state.serverConnected && state.customProviders.isEmpty)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        let model = "headless-fixture-model-" + UUID().uuidString
        let provider = LocalProviderConfig(id: "headless-fixture-" + UUID().uuidString, kind: .strata,
            host: "127.0.0.1", port: 1, models: [model])
        defaults.set(try JSONEncoder().encode([provider]), forKey: LocalProviderLogic.storageKey)
        // The already selected saved route avoids selectProvider's unrelated live health GET.
        state.selectedProviderID = provider.id
        state.selectedModel = model
        state.agentMode = .build
        state.modelRoutingConfiguration = .init(mode: .single)
        let rules = "Use read_file. Preserve confidential material."
        ModelCallParametersStore.set(.init(temperature: 0.23, maxTokens: 73, systemPrompt: rules),
                                     for: model, defaults: defaults)
        let chat = state.createStandaloneSession(title: "Headless A")
        let foreign = state.createStandaloneSession(title: "Headless B")
        state.selectedSession = foreign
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
        Wire.requests.withLock { $0.removeAll() }
        Wire.attempts.withLock { $0 = 0 }
        return .init(defaults: defaults, home: home, state: state, chat: chat, foreign: foreign, model: model, wire: wire)
    }

    private func drain(_ f: Fixture) async throws {
        for _ in 0..<400 {
            if !f.state.environment.headlessTurns.isRunning(f.chat.id) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        _ = f.state.environment.headlessTurns.stop(f.chat.id)
        Issue.record("Synthetic headless API task did not settle")
    }

    @Test("Explicit headless and unmounted API /send enter actual text-only physical wire with genuine Russian and owned parameters")
    func handlerPhysicalProof() async throws {
        // One serial test body so the exact synthetic interceptor is not shared across cases.
        for headless in [true, false] { try await handlerPhysicalProof(headless: headless) }
    }

    private func handlerPhysicalProof(headless: Bool) async throws {
        let f = try fixture()
        defer { f.cleanup() }
        let server = MyCoderAPIServer()
        server.appStateProvider = { f.state }
        let prompt = "Давай обсудим варианты дизайна"
        let data = try JSONSerialization.data(withJSONObject: ["chatId": f.chat.id, "message": prompt, "headless": headless])
        let response = await server.handleSend(body: String(decoding: data, as: UTF8.self), directIO: f.directIO)
        let reply = BrowserAPIHarness.json(response)
        #expect(reply["status"] as? String == "sent")
        #expect(reply["chatId"] as? String == f.chat.id && reply["modelId"] as? String == f.model)
        try await drain(f)
        try #require(f.attempts == 1 && f.bodies.count == 1)
        let encoded = try #require(f.bodies.first)
        let body = try #require(JSONValue.parsedIfJSON(encoded)?.objectValue)
        #expect(body["model"]?.stringValue == f.model && body["stream"]?.boolValue == true)
        #expect(body["max_tokens"] == .number(73) && body["temperature"] == .number(0.23))
        #expect(body["tools"] == nil && body["tool_choice"] == nil)
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.map { $0["role"]?.stringValue } == ["system", "user"])
        #expect(messages.last?["content"]?.stringValue == prompt)
        let system = try #require(messages.first?["content"]?.stringValue)
        #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(system.contains("Explore distinct ideas") && system.contains("This unattended API turn has no tools or project access."))
        #expect(system.contains("[inactive this turn: read_file is unavailable]") && system.contains("Preserve confidential material"))
        #expect(!system.contains("RED→GREEN") && !system.contains("SW.IMPLEMENT"))
        let rows = f.state.databaseBridge.loadMessages(sessionId: f.chat.id)
        #expect(rows.map { $0.content } == [prompt, "Synthetic answer"])
        #expect(rows.map { $0.role } == [.user, .assistant])
        #expect(f.state.environment.turnPhases.phase(for: f.chat.id) == .finished)
        #expect(f.state.databaseBridge.loadMessages(sessionId: f.foreign.id).isEmpty)
    }

    @Test("Unmounted API cannot fall back to a second writer while exact saved chat compiles under its owner reservation")
    func unmountedCompilingReservationRefusesBeforeWire() async throws {
        let f = try fixture()
        defer { f.cleanup() }
        let state = f.state
        let chat = f.chat.id
        let database = state.databaseBridge.db
        let sql = try #require(database.db)
        let activity = state.environment.workspaceActivity
        let phases = state.environment.turnPhases
        let reservation = try #require(activity.reserve(chat, for: phases))
        state.beginContextCompilation(sessionID: chat)
        defer {
            state.endContextCompilation(sessionID: chat)
            activity.release(chat, token: reservation)
        }
        try #require(activity.hasReservation(chat, for: phases)
            && phases.phase(for: chat)?.isActive != true
            && state.contextCompilingSessionIDs.contains(chat))

        // Already-resolved delivery must protect the retained target even
        // while a different chat is selected and no mounted subscriber exists.
        let originalSelection = state.selectedSession?.id
        let originalProvider = state.selectedProviderID
        let originalModel = state.selectedModel
        let originalVariant = state.selectedVariant
        let beforeDeliveryChanges = sql.totalChanges
        let resolved = MyCoderAPIServer.ResolvedSendTarget(chatID: chat, providerID: originalProvider, modelID: f.model)
        let delivery = MyCoderAPIServer.deliver(resolved, message: "Synthetic reserved destination",
            headless: false, state: state, directIO: f.directIO)
        guard case .failure(.busy) = delivery,
              !state.environment.headlessTurns.isRunning(chat) else {
            _ = state.environment.headlessTurns.stop(chat)
            try await drain(f)
            Issue.record("An unclaimed mounted offer borrowed the same chat reservation for a headless turn")
            return
        }
        #expect(state.selectedSession?.id == originalSelection && state.selectedProviderID == originalProvider)
        #expect(state.selectedModel == originalModel && state.selectedVariant == originalVariant)
        #expect(sql.totalChanges == beforeDeliveryChanges)

        // The public API is allowed to offer the compiling chat to a mounted
        // queue; with no subscriber and no route override it must still refuse
        // without mutating the selected saved chat or starting the fake wire.
        state.selectedSession = f.chat
        try #require(state.isCompilingContext && state.selectedSession?.id == chat)
        let beforeDispatchChanges = sql.totalChanges
        let dispatch = MyCoderAPIServer.dispatchAPISend(appState: state, providerId: nil, modelId: nil,
            chatId: chat, message: "Synthetic reserved API request", headless: false, directIO: f.directIO)
        guard case .failure(.busy) = dispatch,
              !state.environment.headlessTurns.isRunning(chat) else {
            _ = state.environment.headlessTurns.stop(chat)
            try await drain(f)
            Issue.record("API accepted an unattended successor into an owned compiling chat")
            return
        }
        #expect(state.selectedSession?.id == chat && state.selectedProviderID == originalProvider)
        #expect(state.selectedModel == originalModel && state.selectedVariant == originalVariant)
        #expect(sql.totalChanges == beforeDispatchChanges)
        #expect(activity.hasReservation(chat, for: phases) && phases.phase(for: chat)?.isActive != true)
        try await Task.sleep(for: .milliseconds(20))
        #expect(f.attempts == 0 && f.bodies.isEmpty)
        #expect(state.databaseBridge.loadMessages(sessionId: chat).isEmpty)
        #expect(state.databaseBridge.loadMessages(sessionId: f.foreign.id).isEmpty)
        #expect(!state.environment.headlessTurns.isRunning(chat))
    }

    @Test("Physical same-byte authored part replacement before the API task retires without provider or terminal write")
    func stalePhysicalOwnerNoWire() async throws {
        let f = try fixture()
        defer { f.cleanup() }
        // No await before the mutation: API dispatch synchronously stores the genuine human,
        // then creates the actual async task which owns the upcoming provider.
        let target = try MyCoderAPIServer.dispatchAPISend(appState: f.state,
            providerId: nil, modelId: nil, chatId: f.chat.id, message: "Brainstorm possibilities",
            headless: true, directIO: f.directIO).get()
        let receipt = try #require(target.receipt)
        let human = try #require(f.state.databaseBridge.loadMessages(sessionId: f.chat.id).last)
        let sql = try #require(f.state.databaseBridge.db.db)
        try sql.run("UPDATE message_parts SET id='replaced-private-part' WHERE message_id=? COLLATE BINARY", human.id)
        try await drain(f)
        #expect(f.attempts == 0 && f.bodies.isEmpty)
        #expect(receipt.error == "Headless chat changed")
        #expect(f.state.databaseBridge.loadMessages(sessionId: f.chat.id).map { $0.content } == ["Brainstorm possibilities"])
        #expect(f.state.databaseBridge.loadMessages(sessionId: f.foreign.id).isEmpty)
    }
}
