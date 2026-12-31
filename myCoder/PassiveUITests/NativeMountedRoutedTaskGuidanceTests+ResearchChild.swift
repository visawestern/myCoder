#if DEBUG
import Foundation
import Network
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Two independent fake endpoints, each bound to IPv4 loopback and its own OS-assigned
/// port. They accept only complete unauthenticated JSON POSTs for their original model.
private final class MountedResearchChildHTTP: Sendable {
    struct Reply: Sendable {
        let body: Data
        let contentType: String
    }

    private struct Pending: Sendable {
        let connection: NWConnection
        let reply: Reply
    }

    private struct State: Sendable {
        var port: UInt16?
        var failed = false
        var bodies: [Data] = []
        var refusals = 0
        var held: Pending?
        var released = false
        var connections: [NWConnection] = []
    }

    let model: String
    let streaming: Bool
    private let listener: NWListener
    private let responses: [Reply]
    private let holdFirst: Bool
    private let queue = DispatchQueue(label: "mycoder-mounted-research-child-" + UUID().uuidString)
    private let state = SendableBox(State())
    private static let headerTerminator = Data("\r\n\r\n".utf8)
    private static let maximumRequestBytes = 1_048_576

    init(model: String, streaming: Bool, responses: [Reply], holdFirst: Bool = false) throws {
        self.model = model
        self.streaming = streaming
        self.responses = responses
        self.holdFirst = holdFirst
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = false
        listener = try NWListener(using: parameters, on: .any)
    }

    var bodies: [Data] { state.value.bodies }
    var refusals: Int { state.value.refusals }
    var hasHeldResponse: Bool { state.value.held != nil }

    /// - Input: dedicated loopback TCP parameters, never a fixed or wildcard port.
    /// - Output: the OS-assigned positive port or a bounded test failure.
    /// - What: await readiness without blocking the main actor.
    /// - Dependencies: NWListener and the private callback queue.
    func start() async throws -> Int {
        listener.stateUpdateHandler = { [weak self] status in
            guard let self else { return }
            switch status {
            case .ready:
                self.state.mutate { $0.port = self.listener.port?.rawValue }
            case .failed, .cancelled: self.state.mutate { $0.failed = true }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.state.mutate { $0.connections.append(connection) }
            connection.start(queue: self.queue)
            self.read(connection, prefix: Data())
            self.queue.asyncAfter(deadline: .now() + 15) { connection.cancel() }
        }
        listener.start(queue: queue)
        for _ in 0..<200 {
            let current = state.value
            if let port = current.port, port > 0 { return Int(port) }
            if current.failed { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        stop()
        throw CancellationError()
    }

    func release() {
        let pending = state.update { value -> Pending? in
            value.released = true
            defer { value.held = nil }
            return value.held
        }
        if let pending { send(pending.connection, reply: pending.reply) }
    }

    func stop() {
        listener.cancel()
        let connections = state.update { value -> [NWConnection] in
            value.failed = true
            value.held = nil
            defer { value.connections.removeAll() }
            return value.connections
        }
        for connection in connections { connection.cancel() }
    }

    /// - Input: one connection and bounded HTTP fragments.
    /// - Output: complete exact POST body, held scripted reply, or refusal.
    /// - What: never infer receipt from a partial packet; reject unexpected paths/headers/models.
    /// - Dependencies: Content-Length framing, JSONSerialization and exact loopback origin.
    private func read(_ connection: NWConnection, prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] bytes, _, complete, error in
            guard let self else { connection.cancel(); return }
            var data = prefix
            if let bytes { data.append(bytes) }
            guard error == nil, data.count <= Self.maximumRequestBytes else { self.refuse(connection); return }
            guard let end = data.range(of: Self.headerTerminator) else {
                if complete { self.refuse(connection) } else { self.read(connection, prefix: data) }
                return
            }
            guard let length = self.contentLength(Data(data[..<end.lowerBound])),
                  length > 0, length <= Self.maximumRequestBytes - end.upperBound else {
                self.refuse(connection); return
            }
            let body = Data(data[end.upperBound...])
            if body.count < length, !complete { self.read(connection, prefix: data); return }
            guard body.count == length, self.validPayload(body) else { self.refuse(connection); return }
            let action = self.state.update { value -> (Reply?, Bool) in
                let index = value.bodies.count
                value.bodies.append(body)
                guard self.responses.indices.contains(index) else { return (nil, false) }
                let reply = self.responses[index]
                if self.holdFirst, index == 0, !value.released {
                    value.held = Pending(connection: connection, reply: reply)
                    return (nil, true)
                }
                return (reply, false)
            }
            if let reply = action.0 { self.send(connection, reply: reply) }
            else if !action.1 { self.refuse(connection) }
        }
    }

    /// - Input: exact HTTP request header, excluding the separator.
    /// - Output: body length only when the request is an unauthenticated POST to this server.
    /// - What: reject cookies, proxy/auth headers, alternate paths and chunked/ambiguous framing.
    /// - Dependencies: local port already observed by the listener and HTTP/1.1.
    private func contentLength(_ bytes: Data) -> Int? {
        guard let text = String(data: bytes, encoding: .utf8), let port = state.value.port else { return nil }
        let rows = text.components(separatedBy: "\r\n")
        guard rows.first == "POST /v1/chat/completions HTTP/1.1" else { return nil }
        var headers: [String: String] = [:]
        for row in rows.dropFirst() {
            guard let separator = row.firstIndex(of: ":") else { return nil }
            let name = row[..<separator].lowercased(), value = row[row.index(after: separator)...]
                .trimmingCharacters(in: .whitespaces)
            guard headers.updateValue(value, forKey: name) == nil else { return nil }
        }
        guard headers["host"] == "127.0.0.1:\(port)",
              headers["authorization"] == nil, headers["proxy-authorization"] == nil,
              headers["cookie"] == nil, headers["transfer-encoding"] == nil,
              headers["expect"] == nil, let length = headers["content-length"] else { return nil }
        return Int(length)
    }

    private func validPayload(_ body: Data) -> Bool {
        guard let decoded = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              decoded["model"] as? String == model,
              (decoded["stream"] as? Bool ?? false) == streaming,
              let messages = decoded["messages"] as? [[String: Any]], !messages.isEmpty else { return false }
        return true
    }

    private func refuse(_ connection: NWConnection) {
        state.mutate { $0.refusals += 1 }
        send(connection, reply: .init(body: Data(#"{"error":"unexpected private fixture request"}"#.utf8),
             contentType: "application/json"), status: "400 Bad Request")
    }

    /// - Input: one admitted connection and exact scripted data.
    /// - Output: one bounded HTTP response, then close the connection.
    /// - What: no fallback, no proxy and no forwarded requests.
    /// - Dependencies: NWConnection.
    private func send(_ connection: NWConnection, reply: Reply, status: String = "200 OK") {
        var response = Data(("HTTP/1.1 \(status)\r\nContent-Type: \(reply.contentType)\r\n"
            + "Content-Length: \(reply.body.count)\r\nConnection: close\r\n\r\n").utf8)
        response.append(reply.body)
        connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
    }
}

extension NativeMountedRoutedTaskGuidanceTests {
    private enum ResearchChildScenario: CaseIterable, Sendable, Equatable {
        case positive, backgroundPositive, missingResearch, disabledResearch, routeBeforeChild, staleHuman, staleResearch, stopped

        var isPositive: Bool { self == .positive || self == .backgroundPositive }
        var childExpected: Bool { isPositive || self == .staleHuman || self == .staleResearch || self == .stopped }
        var lateChild: Bool { childExpected && !isPositive }
        var holdWriter: Bool { self == .routeBeforeChild || self == .backgroundPositive }
        var writerCanContinue: Bool { self != .staleHuman && self != .stopped }
    }

    private static let researchDescription = "Model assigned inspection"
    private static let researchAssignment = "Read marker.txt, then request a write. This is model evidence, not the human request."
    private static let originalResearchHumanRequest = "Делегируй субагенту исследование содержимого файла marker.txt; сообщи результат."
    private static let childSuccess = "Fixture child research completed"
    private static let parentSuccess = "Fixture writer completed"
    private static let lateChildPayload = "UNACCEPTABLE_LATE_CHILD_REPLY"

    @Test("Actual native writer task reaches only the saved explicit research child and refuses stale or unauthorized dispatch",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ROUTED_RESEARCH_LOOPBACK"] == "1"),
          arguments: ResearchChildScenario.allCases)
    private func mountedResearchChild(scenario: ResearchChildScenario) async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .build, rolesUseTools: true) {
            panel, state, store, defaults, originalProvider, chat, foreign in
            try await exerciseResearchChild(panel: panel, state: state, store: store, defaults: defaults,
                originalProvider: originalProvider, chat: chat, foreign: foreign, scenario: scenario)
        }
    }

    /// - Input: synthetic mounted parent, original fixture provider, and explicit research case.
    /// - Output: actual native writer and research-child requests, storage and refusal evidence.
    /// - What: both endpoints are genuine isolated loopback HTTP; use the real host and no test-only writer-session bypass.
    /// - Dependencies: exact native composer capture, saved routing and SubagentRunner launch.
    private func exerciseResearchChild(panel: ChatPanelView, state: AppState, store: MessageStore,
        defaults: TestDefaults, originalProvider: LocalProviderConfig, chat: ChatSession, foreign: ChatSession,
        scenario: ResearchChildScenario) async throws {
        let root = URL(fileURLWithPath: chat.directory, isDirectory: true)
        let marker = "ORIGINAL_PROJECT_READ_" + UUID().uuidString
        try marker.write(to: root.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
        let writerCall = try Self.researchTaskSSE()
        let writerFinal = try Self.researchSSE(delta: ["content": Self.parentSuccess], finish: "stop")
        let writer = try MountedResearchChildHTTP(model: originalProvider.models[0], streaming: true,
            responses: [writerCall, writerFinal], holdFirst: scenario.holdWriter)
        let fence = String(repeating: "\u{0060}", count: 3)
        let childResponses = try (scenario.lateChild ? [Self.lateChildPayload] : [
            fence + "tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"marker.txt\"}}\n" + fence,
            fence + "tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"forbidden.txt\",\"content\":\"MUST_NOT_WRITE\"}}\n" + fence,
            Self.childSuccess
        ]).map { try Self.researchJSON($0) }
        let child = try MountedResearchChildHTTP(model: "synthetic-explicit-research-model", streaming: false,
            responses: childResponses, holdFirst: scenario.lateChild)
        defer { writer.stop(); child.stop() }
        let writerPort = try await writer.start()
        let childPort = try await child.start()
        try #require(writerPort != childPort)
        var provider = originalProvider
        provider.port = writerPort
        let research = LocalProviderConfig(id: "native-research-fixture-" + UUID().uuidString,
            kind: .strata, host: "127.0.0.1", port: childPort, models: [child.model])
        try #require(provider.host == "127.0.0.1" && provider.username.isEmpty && research.username.isEmpty)
        defaults.set(try JSONEncoder().encode([provider, research]), forKey: LocalProviderLogic.storageKey)
        state.accessLevel = .editAutomatically
        var configuration = ModelRoutingConfiguration(mode: .perRole, assignments: [
            .correction: .init(providerID: provider.id, modelID: provider.models[1])
        ], rolesUseTools: true)
        if scenario != .missingResearch {
            configuration.assignments[.research] = .init(providerID: research.id, modelID: research.models[0])
        }
        if scenario == .disabledResearch { configuration.enabledRoles = Set(ModelRole.allCases).subtracting([.research]) }
        state.modelRoutingConfiguration = configuration
        state.modelRoutingStore.saveChat(configuration, sessionID: chat.id)
        try #require(state.modelRoutingStore.configuration(projectRoot: chat.directory, sessionID: chat.id) == configuration)
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let environment = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && environment["MIMO_TEST_MODE"] == "1")
        let scratchPath = try #require(environment["MYCODER_TEST_TMP"])
        try #require(scratchPath.hasPrefix("/"))
        // Foundation can spell an existing temp root differently from a
        // not-yet-created child. Resolve first, then normalize only Darwin's
        // system aliases; no other directory prefix or symlink is accepted.
        func canonicalComponents(_ url: URL) -> [String] {
            var parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            if parts.starts(with: ["/", "tmp"]) || parts.starts(with: ["/", "var", "folders"]) {
                parts.insert("private", at: 1)
            }
            return parts
        }
        let scratch = URL(fileURLWithPath: scratchPath, isDirectory: true)
        let scratchParts = canonicalComponents(scratch)
        let allowedRoots = ["/private/tmp", "/private/var/folders"].map {
            canonicalComponents(URL(fileURLWithPath: $0, isDirectory: true))
        }
        let isPrivateScratch = allowedRoots.contains { rootParts in
            scratchParts.count > rootParts.count && scratchParts.starts(with: rootParts)
        }
        try #require(isPrivateScratch)
        let privateHomePath = try #require(environment["CFFIXED_USER_HOME"])
        try #require(privateHomePath.hasPrefix("/"))
        let declaredHome = URL(fileURLWithPath: privateHomePath, isDirectory: true)
        let foundationHome = FileManager.default.homeDirectoryForCurrentUser
        let homeParts = canonicalComponents(foundationHome)
        try #require(canonicalComponents(declaredHome) == homeParts && homeParts.count > scratchParts.count
            && homeParts.starts(with: scratchParts))
        let undoParts = canonicalComponents(ProjectDatabaseManager.defaultHomeDirectory)
        try #require(undoParts == scratchParts + ["mycoder-tests", "default-home"])
        // This research-child fixture grants no browser route. Configure an empty private
        // profile only as a guard against a regression that erroneously acquires a bridge;
        // the actual routed input below must leave the manager untouched.
        let emptyProfile = root.appendingPathComponent("private-empty-browser-profile", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyProfile, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let browser = AntiBrowserTabManager.shared
        try #require(!browser.hasLiveSession && EngineStatusCenter.shared.phase == .idle,
            "Run this exact selector with fresh private test-process browser state")
        browser.configure(apiPort: writerPort, profileDir: emptyProfile)
        defer { browser.resetConfiguration() }

        let prompt = Self.originalResearchHumanRequest
        let predecessorValue = try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id)
        let predecessor = try #require(predecessorValue)
        let authored = panel.captureGuidanceForSend(origin: .composerHuman, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        let capture = try #require(authored.routed)
        try #require(capture.reserve(prompt: prompt, sessionID: chat.id))
        let staged = await RoutedComposerGuidanceSlot.$current.withValue(capture) {
            await panel.prepareDirectSendTurn(text: prompt, files: [], images: [], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id, capturedPredecessor: predecessor)
        }
        let prepared = try #require(staged)
        let routes = try #require(prepared.capturedRoutedRoleRoutes)
        let authority = try #require(prepared.capturedRoutedWriterAuthorization)
        try #require(authority.registry != nil && routes.hasExecutionWriter)
        try #require(routes.toolCallRepairRoute == nil, "This fixture has no authorized repair role or repair fallback")
        let explicit = scenario != .missingResearch && scenario != .disabledResearch
        try #require((routes.delegatedResearchTarget?.model == research.models[0]) == explicit)
        if explicit { try #require(routes.delegatedResearchTarget?.baseURL == research.apiBaseURL + "/v1") }
        let admission = try #require(capture.admit(panel: panel, prepared: prepared))
        let plan = try #require(admission.guidance.plan)
        let bindings = try #require(prepared.capturedMCPBindingsForDirectTurn([]))
        let legacy = panel.directSendInstruction(prepared: prepared, message: prompt, localPlan: nil,
            fullWindowTokens: 8192, mcpTools: [], mcpUnavailable: [], capturedMCPBindings: bindings, homeDirectory: root)
        let composition = try #require(panel.makeRoutedGuidedInstruction(admission, prepared: prepared, existing: legacy))
        try #require(composition.receipt == plan.receipt && composition.instruction.contract.capturedAdmission != nil)
        try #require(composition.instruction.contract.names.contains("task"))
        try #require(composition.instruction.contract.names.contains("read_file"))
        let human = try #require(prepared.appendedUserMessageID)
        let turn = state.beginGeneration(sessionID: chat.id, assistantID: prepared.assistantID, awaitingDispatch: false)
        let phases = state.environment.turnPhases
        defer {
            if let current = phases.turn(for: chat.id), phases.isActive(current) { _ = state.endGeneration(current, phase: .cancelled) }
        }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        let owner = try #require(admission.dispatchOwner(state: state))
        try #require(owner.current())
        let input = RoutedToolTurnInput(assistantID: prepared.assistantID, sendSessionID: chat.id,
            request: prompt, modelText: prompt, files: [], images: [], preparation: .init(modelText: prompt, status: .disabled),
            instruction: composition.instruction, agentMode: .build, isProjectlessTurn: false,
            ordinaryPredecessorScope: predecessor, capturedWriterAuthorization: authority,
            capturedReaderRegistry: prepared.capturedRoutedReaderRegistry, capturedRoleRoutes: routes,
            roleGuidance: composition.roleGuidance, guidanceOwner: owner, capturedBrowserTab: nil)
        let execution = try #require(routes.directRoleTarget(for: .execution))
        try #require(execution.model == provider.models[0] && execution.baseURL == provider.apiBaseURL + "/v1")
        let target = RoutedToolTurnLogic.WriterTarget(providerID: execution.providerID, baseURL: execution.baseURL,
            apiKey: execution.apiKey, model: execution.model)
        try #require(routes.permits(role: .execution, writer: target))
        let presenter = ChatRoutedTurnPresenter(view: panel, turn: turn)
        let writerText = composition.roleGuidance.writerText(evidence: prompt)
        let pending = Task { @MainActor in
            await presenter.runWriter(target: target, text: writerText, messageID: input.assistantID, input: input)
        }
        defer { pending.cancel(); writer.release(); child.release() }
        if scenario.holdWriter || scenario.lateChild {
            let held = scenario.holdWriter ? writer : child
            for _ in 0..<200 {
                if held.hasHeldResponse { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            try #require(held.hasHeldResponse && held.bodies.count == 1)
            if scenario == .backgroundPositive {
                state.selectedSession = foreign
                store.currentSessionID = foreign.id
                state.modelRoutingConfiguration = .init(mode: .single)
                try #require(owner.current())
                #expect(state.modelRoutingStore.configuration(projectRoot: chat.directory, sessionID: chat.id) == configuration)
            } else if scenario == .staleHuman {
                let sql = try #require(state.databaseBridge.db.db)
                try sql.run("UPDATE messages SET content=? WHERE id=?", "Replacement human", human)
                try #require(!owner.current())
            } else if scenario == .stopped {
                panel.stopGeneration()
                try #require(phases.phase(for: chat.id) == .cancelled)
            } else {
                configuration.assignments.removeValue(forKey: .research)
                state.modelRoutingStore.saveChat(configuration, sessionID: chat.id)
                try #require(owner.current())
            }
            held.release()
        }
        let answer = await pending.value
        try verifyResearchChildResult(writer: writer, child: child, state: state, store: store,
            chat: chat, foreign: foreign, human: human, marker: marker, answer: answer, scenario: scenario)
        presenter.finish(input, messageID: input.assistantID, entries: [], text: nil, writerAnswered: true)
        #expect(!browser.hasLiveSession && EngineStatusCenter.shared.phase == .idle)
    }

    /// - Input: complete physical fixture receipts and persisted original parent/child.
    /// - Output: explicit provenance, successful read, denied mutation or exact stale non-delivery.
    /// - What: success is not inferred from the UI marker; inspect actual requests and SQLite.
    /// - Dependencies: the captured writer and independent child HTTP bodies and session rows.
    private func verifyResearchChildResult(writer: MountedResearchChildHTTP, child: MountedResearchChildHTTP,
        state: AppState, store: MessageStore, chat: ChatSession, foreign: ChatSession, human: String,
        marker: String, answer: String, scenario: ResearchChildScenario) throws {
        #expect(writer.refusals == 0 && child.refusals == 0)
        #expect(writer.bodies.count == (scenario.writerCanContinue ? 2 : 1))
        #expect(child.bodies.count == (scenario.isPositive ? 3 : scenario.childExpected ? 1 : 0))
        if scenario.writerCanContinue {
            #expect(answer == Self.parentSuccess)
            let second = try #require(writer.bodies.last)
            let body = String(decoding: second, as: UTF8.self)
            #expect(body.contains(scenario.isPositive ? Self.childSuccess : CapturedSubagentGuidance.unavailable))
            #expect(!body.contains(Self.lateChildPayload))
        }
        let db = state.databaseBridge.db
        let children = try db.childSessions(parentId: chat.id)
        #expect(children.count == (scenario.childExpected ? 1 : 0))
        if scenario.childExpected {
            let record = try #require(children.first)
            let request = try #require(child.bodies.first)
            let json = try #require(try JSONSerialization.jsonObject(with: request) as? [String: Any])
            let messages = try #require(json["messages"] as? [[String: Any]])
            let system = try #require(messages.first?["content"] as? String)
            let assignment = try #require(messages.last?["content"] as? String)
            #expect(system.contains("READ-ONLY") && system.contains("### read_file"))
            #expect(!system.contains("### write_file") && !system.contains(Self.researchDescription))
            #expect(assignment.contains("Original human request (language and scope reference):\n" + Self.originalResearchHumanRequest))
            #expect(assignment.contains("Parent model's delegated task (not a new human request):\n" + Self.researchAssignment))
            let rows = try db.getMessagesBySession(sessionId: record.id)
            #expect(rows.allSatisfy { $0.role == "assistant" && !$0.content.contains(Self.lateChildPayload) })
            #expect(rows.contains { $0.content.contains(Self.researchAssignment) })
            if scenario.isPositive {
                #expect(record.subagentStatus == SubagentRunner.statusDone)
                try #require(child.bodies.count == 3)
                #expect(String(decoding: child.bodies[1], as: UTF8.self).contains(marker))
                #expect(String(decoding: child.bodies[2], as: UTF8.self).contains("denied: write_file"))
                #expect(rows.contains { $0.content == Self.childSuccess })
            } else {
                #expect(record.subagentStatus != SubagentRunner.statusDone)
                #expect(rows.count == 1)
            }
        }
        let parentRows = try db.getMessagesBySession(sessionId: chat.id)
        #expect(parentRows.filter { $0.role == "user" }.map(\.id) == [human])
        #expect(parentRows.allSatisfy { !$0.content.contains(Self.lateChildPayload) })
        #expect((try db.childSessions(parentId: foreign.id)).isEmpty)
        #expect((try db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: chat.directory + "/forbidden.txt"))
        #expect(state.pendingQuestionRequest == nil)
        #expect(store.messages(in: chat.id).allSatisfy { $0.pendingApprovals.isEmpty })
    }

    private static func researchTaskSSE() throws -> MountedResearchChildHTTP.Reply {
        let arguments = try JSONSerialization.data(withJSONObject: [
            "description": researchDescription, "prompt": researchAssignment, "subagentType": "general"
        ])
        let call: [String: Any] = ["index": 0, "id": "research-fixture-task", "type": "function",
            "function": ["name": "task", "arguments": String(decoding: arguments, as: UTF8.self)]]
        return try researchSSE(delta: ["tool_calls": [call]], finish: "tool_calls")
    }

    private static func researchJSON(_ text: String) throws -> MountedResearchChildHTTP.Reply {
        let data = try JSONSerialization.data(withJSONObject: [
            "choices": [["message": ["role": "assistant", "content": text], "finish_reason": "stop"]]
        ])
        return .init(body: data, contentType: "application/json")
    }

    private static func researchSSE(delta: [String: Any], finish: String) throws -> MountedResearchChildHTTP.Reply {
        let first = try JSONSerialization.data(withJSONObject: ["choices": [["delta": delta]]])
        let last = try JSONSerialization.data(withJSONObject: ["choices": [["delta": [String: Any](), "finish_reason": finish]]])
        let wire = "data: " + String(decoding: first, as: UTF8.self) + "\n\ndata: "
            + String(decoding: last, as: UTF8.self) + "\n\ndata: [DONE]\n\n"
        return .init(body: Data(wire.utf8), contentType: "text/event-stream")
    }
}
#endif
