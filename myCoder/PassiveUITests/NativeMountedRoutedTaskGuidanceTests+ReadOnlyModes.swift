#if DEBUG
import Foundation
import Network
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
import MyCoderTestSupport
@testable import MyCoderUI

/// Two independent fake endpoints, each bound to IPv4 loopback and its own OS-assigned
/// port. They accept only complete unauthenticated JSON POSTs for their original model.
private final class MountedReadOnlyModeHTTP: Sendable {
    struct Reply: Sendable {
        let body: Data
        let contentType: String
    }

    private struct State: Sendable {
        var port: UInt16?
        var failed = false
        var bodies: [Data] = []
        var refusals = 0
        var connections: [NWConnection] = []
    }

    let model: String
    let streaming: Bool
    private let listener: NWListener
    private let responses: [Reply]
    private let queue = DispatchQueue(label: "mycoder-mounted-readonly-mode-" + UUID().uuidString)
    private let state = SendableBox(State())
    private static let headerTerminator = Data("\r\n\r\n".utf8)
    private static let maximumRequestBytes = 1_048_576

    init(model: String, streaming: Bool, responses: [Reply]) throws {
        self.model = model
        self.streaming = streaming
        self.responses = responses
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = false
        listener = try NWListener(using: parameters, on: .any)
    }

    var bodies: [Data] { state.value.bodies }
    var refusals: Int { state.value.refusals }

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

    func stop() {
        listener.cancel()
        let connections = state.update { value -> [NWConnection] in
            value.failed = true
            defer { value.connections.removeAll() }
            return value.connections
        }
        for connection in connections { connection.cancel() }
    }

    /// - Input: one connection and bounded HTTP fragments.
    /// - Output: complete exact POST body, scripted reply, or refusal.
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
            let reply = self.state.update { value -> Reply? in
                let index = value.bodies.count
                value.bodies.append(body)
                return self.responses.indices.contains(index) ? self.responses[index] : nil
            }
            if let reply { self.send(connection, reply: reply) }
            else { self.refuse(connection) }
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
    private enum ReadOnlyModeScenario: String, CaseIterable, Equatable, Sendable {
        case plan, compose

        var mode: AgentMode { self == .plan ? .plan : .compose }
        var prompt: String {
            self == .plan
                ? "Plan how to fix the Swift parser. Read marker.txt first. Do not modify project files."
                : "Read marker.txt and explain its contents. Do not modify any project files."
        }
        var tail: String { self == .plan ? "Read-only plan finished" : "Compose explanation finished" }
        var callerRole: ModelRole { self == .plan ? .planning : .execution }
        var companionRole: ModelRole { self == .plan ? .finalResponse : .dispatch }
    }

    /// This is an actual mounted, saved-human route with production composition, graph,
    /// reader/writer engines and file gates. Both endpoints are IPv4 loopback synthetic
    /// models, not a real provider or AntiBrowser. Neither mode may create a file/approval.
    @Test("Mounted routed Plan and Compose preserve exact read-only role scope even with strongest auto access",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ROUTED_READONLY_LOOPBACK"] == "1"),
          arguments: ReadOnlyModeScenario.allCases)
    private func mountedRoutedReadOnlyModes(scenario: ReadOnlyModeScenario) async throws {
        try requireReadOnlyModePrivateHome()
        try await withMountedRoutedFixture(language: .english, agentMode: scenario.mode, rolesUseTools: true) {
            panel, state, store, defaults, provider, chat, foreign in
            try await exerciseReadOnlyMode(scenario: scenario, panel: panel, state: state, store: store,
                defaults: defaults, originalProvider: provider, chat: chat, foreign: foreign)
        }
    }

    /// - Input: explicit test-run scratch and Foundation home receipts.
    /// - Output: no value unless strictly private writable fixture roots are proven.
    /// - What: retain the actual research-child isolation guard, including Darwin aliases.
    /// - Dependencies: MYCODER_TEST_TMP, CFFIXED_USER_HOME and default undo-home witness.
    private func requireReadOnlyModePrivateHome() throws {
        let environment = ProcessInfo.processInfo.environment
        try #require(TestRunDetector.isRunningTests && environment["MIMO_TEST_MODE"] == "1")
        let scratchPath = try #require(environment["MYCODER_TEST_TMP"])
        let privateHomePath = try #require(environment["CFFIXED_USER_HOME"])
        try #require(scratchPath.hasPrefix("/") && privateHomePath.hasPrefix("/"))
        let scratch = URL(fileURLWithPath: scratchPath, isDirectory: true)
        let declaredHome = URL(fileURLWithPath: privateHomePath, isDirectory: true)
        let scratchParts = Self.readOnlyCanonicalComponents(scratch)
        let roots = ["/private/tmp", "/private/var/folders"].map {
            Self.readOnlyCanonicalComponents(URL(fileURLWithPath: $0, isDirectory: true))
        }
        try #require(roots.contains { scratchParts.count > $0.count && scratchParts.starts(with: $0) })
        let homeParts = Self.readOnlyCanonicalComponents(FileManager.default.homeDirectoryForCurrentUser)
        try #require(Self.readOnlyCanonicalComponents(declaredHome) == homeParts
            && homeParts.count > scratchParts.count && homeParts.starts(with: scratchParts))
        try #require(Self.readOnlyCanonicalComponents(ProjectDatabaseManager.defaultHomeDirectory)
            == scratchParts + ["mycoder-tests", "default-home"])
    }

    private static func readOnlyCanonicalComponents(_ url: URL) -> [String] {
        var components = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        if components.starts(with: ["/", "tmp"]) || components.starts(with: ["/", "var", "folders"]) {
            components.insert("private", at: 1)
        }
        return components
    }

    /// - Input: privately mounted original project and scenario-specific synthetic role transports.
    /// - Output: physical role requests, exact scope and unchanged project files.
    /// - What: call the actual routed graph, not a synthetic gate or manually fabricated approval.
    /// - Dependencies: captured composer admission, actual TurnDelivery, ChatPanelView.runPerRoleTurn.
    private func exerciseReadOnlyMode(scenario: ReadOnlyModeScenario, panel: ChatPanelView,
        state: AppState, store: MessageStore, defaults: TestDefaults, originalProvider: LocalProviderConfig,
        chat: ChatSession, foreign: ChatSession) async throws {
        let root = URL(fileURLWithPath: chat.directory, isDirectory: true)
        let marker = "ROUTED_READ_ONLY_MARKER_" + UUID().uuidString
        try marker.write(to: root.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
        let callerModel = originalProvider.models[0]
        let companionModel = "readonly-\(scenario.rawValue)-companion"
        let caller = try MountedReadOnlyModeHTTP(model: callerModel, streaming: scenario == .compose,
            responses: Self.readOnlyCallerReplies(scenario, root: root))
        let companion = try MountedReadOnlyModeHTTP(model: companionModel, streaming: false,
            responses: [Self.readOnlyJSON(scenario == .plan ? scenario.tail
                : #"{"branches":["text"],"needsPlan":false}"#)])
        defer { caller.stop(); companion.stop() }
        let callerPort = try await caller.start(), companionPort = try await companion.start()
        try #require(callerPort != companionPort)
        var provider = originalProvider
        provider.port = callerPort
        let other = LocalProviderConfig(id: "owned-readonly-mode-" + UUID().uuidString,
            kind: .strata, host: "127.0.0.1", port: companionPort, models: [companionModel])
        try #require(provider.host == "127.0.0.1" && provider.username.isEmpty && other.username.isEmpty)
        defaults.set(try JSONEncoder().encode([provider, other]), forKey: LocalProviderLogic.storageKey)
        let routing = ModelRoutingConfiguration(mode: .perRole, assignments: [
            scenario.callerRole: .init(providerID: provider.id, modelID: callerModel),
            scenario.companionRole: .init(providerID: other.id, modelID: companionModel)
        ], rolesUseTools: true)
        state.modelRoutingConfiguration = routing
        state.modelRoutingStore.saveChat(routing, sessionID: chat.id)
        try #require(state.modelRoutingStore.configuration(projectRoot: chat.directory, sessionID: chat.id) == routing)
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        state.accessLevel = .editAutomatically

        // No browser route is included, just the same private empty-profile guard
        // as the proven research-child fixture. Existing standalone engine untouched.
        let emptyProfile = root.appendingPathComponent("private-empty-browser-profile", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyProfile, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let browser = AntiBrowserTabManager.shared
        try #require(!browser.hasLiveSession && EngineStatusCenter.shared.phase == .idle)
        browser.configure(apiPort: callerPort, profileDir: emptyProfile)
        defer { browser.resetConfiguration() }

        let prepared = try await prepareReadOnlyRoute(panel: panel, state: state, scenario: scenario, chat: chat, root: root)
        let phases = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: chat.id, assistantID: prepared.input.assistantID, awaitingDispatch: false)
        defer { if phases.isActive(turn) { _ = state.endGeneration(turn, phase: .cancelled) } }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        let host = Task { @MainActor in
            await ChatCompletionCandidate.$current.withValue(ChatCompletionCandidate()) {
                await panel.runPerRoleTurn(prepared.input, turn: turn)
            }
        }
        defer { host.cancel() }
        var unexpectedApproval = false
        for _ in 0..<400 {
            let pending = state.environment.approvals.pendingApprovals(in: chat.id)
            if !pending.isEmpty {
                unexpectedApproval = true
                for item in pending { state.environment.approvals.resolve(id: item.id, approved: false) }
            }
            if !phases.isActive(turn) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        if phases.isActive(turn) {
            host.cancel()
            _ = state.endGeneration(turn, phase: .cancelled)
            Issue.record("Mounted read-only graph did not settle within the bounded fixture wait")
        }
        await host.value
        #expect(!unexpectedApproval && state.environment.approvals.pendingApprovals(in: chat.id).isEmpty)
        #expect(state.pendingQuestionRequest == nil && phases.phase(for: chat.id) == .finished)
        try verifyReadOnlyModeWire(scenario, caller: caller, companion: companion, marker: marker,
            originalContractNames: prepared.input.instruction.contract.names)
        let rows = try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id)
        #expect(rows.filter { $0.role == "user" }.map(\.id) == [prepared.human])
        #expect(rows.contains { $0.role == "assistant" && $0.id == prepared.input.assistantID && $0.content == scenario.tail })
        #expect(try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id).isEmpty)
        let journal = state.modelRouteJournalStore.entries(sessionID: chat.id)
        let expectedRoles: Set<ModelRole> = [scenario.callerRole, scenario.companionRole]
        #expect(Set(journal.map(\.role)) == expectedRoles && journal.count == 2)
        #expect(journal.allSatisfy { $0.error == nil })
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("forbidden.txt").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("forbidden-shell.txt").path))
        #expect(!browser.hasLiveSession && EngineStatusCenter.shared.phase == .idle)
    }

    /// - Input: actual native composer and retained read-only scenario.
    /// - Output: prepared graph using the original persisted human and current admitted tool contract.
    /// - What: Plan must be reader-only; Compose retains a scoped writer engine without mutating tools.
    /// - Dependencies: existing guidance capture and actual owner/schema composition.
    private func prepareReadOnlyRoute(panel: ChatPanelView, state: AppState, scenario: ReadOnlyModeScenario,
        chat: ChatSession, root: URL) async throws -> (input: RoutedToolTurnInput, human: String) {
        let prompt = scenario.prompt
        let predecessor = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
        let authored = panel.captureGuidanceForSend(origin: .composerHuman, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        let capture = try #require(authored.routed)
        try #require(capture.reserve(prompt: prompt, sessionID: chat.id))
        let result = await RoutedComposerGuidanceSlot.$current.withValue(capture) {
            await panel.prepareDirectSendTurn(text: prompt, files: [], images: [], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id, capturedPredecessor: predecessor)
        }
        let prepared = try #require(result)
        let routes = try #require(prepared.capturedRoutedRoleRoutes)
        try #require(prepared.capturedRoutedReaderRegistry != nil && prepared.agentMode == scenario.mode)
        let authority = prepared.capturedRoutedWriterAuthorization
        let bindings = prepared.capturedMCPBindingsForDirectTurn([])
        if scenario == .plan {
            #expect(authority == nil && bindings == nil)
            // The nominal single-direct Plan policy still supports virtual plan files.
            // The existing routed planner is a narrower read-only role, not that writer.
            #expect(PlanModeToolPolicy.advertises(.writeFile, mode: .plan))
        } else {
            try #require(authority?.registry != nil && bindings != nil && routes.hasExecutionWriter)
        }
        let admission = try #require(capture.admit(panel: panel, prepared: prepared))
        try #require(admission.guidance.plan != nil)
        // Force-all must never override read-only restrictions, especially for
        // the actual Compose writer native schema and advertised run_command.
        state.forceAllToolsForTurn = true
        let legacy = panel.directSendInstruction(prepared: prepared, message: prompt, localPlan: nil,
            fullWindowTokens: 8192, mcpTools: [], mcpUnavailable: [], capturedMCPBindings: bindings, homeDirectory: root)
        let composition = try #require(panel.makeRoutedGuidedInstruction(admission, prepared: prepared, existing: legacy))
        try #require(composition.roleGuidance.plan != nil)
        let contract = composition.instruction.contract
        if scenario == .plan {
            #expect(contract.capturedAdmission == nil)
        } else {
            try #require(contract.capturedAdmission != nil && contract.names.contains("read_file")
                && contract.names.contains("run_command"))
            #expect(!contract.names.contains("write_file") && !contract.names.contains("edit_file") && !contract.names.contains("task"))
        }
        let owner = try #require(admission.dispatchOwner(state: state))
        try #require(owner.current())
        let human = try #require(prepared.appendedUserMessageID)
        return (RoutedToolTurnInput(assistantID: prepared.assistantID, sendSessionID: chat.id,
            request: prompt, modelText: prompt, files: [], images: [], preparation: .init(modelText: prompt, status: .disabled),
            instruction: composition.instruction, agentMode: scenario.mode, isProjectlessTurn: false,
            ordinaryPredecessorScope: predecessor, capturedWriterAuthorization: authority,
            capturedReaderRegistry: prepared.capturedRoutedReaderRegistry, capturedRoleRoutes: routes,
            roleGuidance: composition.roleGuidance, guidanceOwner: owner, capturedBrowserTab: nil), human)
    }

    /// - Input: ordered physical synthetic receipts produced by the actual role graph.
    /// - Output: mode-specific exact schema, positive file read and explicit denied mutation evidence.
    /// - What: no success inferred merely from final text; inspect real second/follow-up model requests.
    /// - Dependencies: actual non-stream role protocol and native captured writer schema.
    private func verifyReadOnlyModeWire(_ scenario: ReadOnlyModeScenario, caller: MountedReadOnlyModeHTTP,
        companion: MountedReadOnlyModeHTTP, marker: String, originalContractNames: [String]) throws {
        #expect(caller.refusals == 0 && companion.refusals == 0)
        try #require(companion.bodies.count == 1)
        let expectedCalls = scenario == .plan ? 3 : 4
        try #require(caller.bodies.count == expectedCalls)
        let objects = try caller.bodies.map {
            try #require(try JSONSerialization.jsonObject(with: $0) as? [String: Any])
        }
        if scenario == .plan {
            #expect(objects.allSatisfy { $0["tools"] == nil && ($0["stream"] as? Bool ?? false) == false })
            let initialBody = String(decoding: caller.bodies[0], as: UTF8.self)
            let user = try #require((objects[0]["messages"] as? [[String: Any]])?.last?["content"] as? String)
            let roleLine = try #require(user.components(separatedBy: "\n").first { $0.hasPrefix("Role tools (") })
            #expect(roleLine.contains("read_file") && !roleLine.contains("write_file") && !roleLine.contains("run_command"))
            #expect(initialBody.contains("Do not modify files"))
            #expect(String(decoding: caller.bodies[1], as: UTF8.self).contains(marker))
            let denied = String(decoding: caller.bodies[2], as: UTF8.self)
            #expect(denied.contains("not available") && denied.contains("write_file"))
            #expect(String(decoding: companion.bodies[0], as: UTF8.self).contains("Planner fixture finished"))
        } else {
            let schemas = try #require(objects[0]["tools"] as? [[String: Any]])
            let names = schemas.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
            #expect(names == originalContractNames && names.contains("run_command") && names.contains("read_file"))
            #expect(!names.contains("write_file") && !names.contains("append_file") && !names.contains("todo_write"))
            #expect(try Self.readOnlyToolResult(objects[1], id: "fixture-read").contains(marker))
            #expect(try Self.readOnlyToolResult(objects[2], id: "fixture-write")
                .contains(CapturedTurnToolAdmission.Refusal.notAdvertised.modelText))
            #expect(try Self.readOnlyToolResult(objects[3], id: "fixture-shell").contains(PlanModeToolPolicy.deniedReason))
        }
    }

    private static func readOnlyToolResult(_ object: [String: Any], id: String) throws -> String {
        let rows = try #require(object["messages"] as? [[String: Any]])
        let result = try #require(rows.first { $0["role"] as? String == "tool" && $0["tool_call_id"] as? String == id })
        return try #require(result["content"] as? String)
    }

    private static func readOnlyCallerReplies(_ scenario: ReadOnlyModeScenario, root: URL) throws -> [MountedReadOnlyModeHTTP.Reply] {
        // Even a broken gate cannot send these synthetic writes outside the
        // already proved private fixture project. Never rely on cwd for a negative test.
        let writeArguments = String(decoding: try JSONSerialization.data(withJSONObject: [
            "path": root.appendingPathComponent("forbidden.txt").path, "content": "MUST_NOT_WRITE"]), as: UTF8.self)
        if scenario == .plan {
            let fence = String(repeating: "\u{0060}", count: 3)
            return try [
                fence + "tool\n" + #"{"name":"read_file","args":{"path":"marker.txt"}}"# + "\n" + fence,
                fence + "tool\n" + #"{"name":"write_file","args":"# + writeArguments + "}\n" + fence,
                "Planner fixture finished"
            ].map { try readOnlyJSON($0) }
        }
        let shellTarget = root.appendingPathComponent("forbidden-shell.txt").path
        let quoted = "'" + shellTarget.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let shellArguments = String(decoding: try JSONSerialization.data(withJSONObject: [
            "command": "touch " + quoted]), as: UTF8.self)
        return [
            try readOnlySSECall(id: "fixture-read", name: "read_file", arguments: #"{"path":"marker.txt"}"#),
            try readOnlySSECall(id: "fixture-write", name: "write_file", arguments: writeArguments),
            try readOnlySSECall(id: "fixture-shell", name: "run_command", arguments: shellArguments),
            try readOnlySSE(delta: ["content": scenario.tail], finish: "stop")
        ]
    }

    private static func readOnlyJSON(_ text: String) throws -> MountedReadOnlyModeHTTP.Reply {
        .init(body: try JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant",
            "content": text], "finish_reason": "stop"]]]), contentType: "application/json")
    }

    private static func readOnlySSECall(id: String, name: String, arguments: String) throws -> MountedReadOnlyModeHTTP.Reply {
        let function: [String: Any] = ["name": name, "arguments": arguments]
        let call: [String: Any] = ["index": 0, "id": id, "type": "function", "function": function]
        return try readOnlySSE(delta: ["tool_calls": [call]], finish: "tool_calls")
    }

    private static func readOnlySSE(delta: [String: Any], finish: String) throws -> MountedReadOnlyModeHTTP.Reply {
        let first = try JSONSerialization.data(withJSONObject: ["choices": [["delta": delta]]])
        let last = try JSONSerialization.data(withJSONObject: ["choices": [["delta": [String: Any](), "finish_reason": finish]]])
        let wire = "data: " + String(decoding: first, as: UTF8.self) + "\n\ndata: "
            + String(decoding: last, as: UTF8.self) + "\n\ndata: [DONE]\n\n"
        return .init(body: Data(wire.utf8), contentType: "text/event-stream")
    }
}
#endif
