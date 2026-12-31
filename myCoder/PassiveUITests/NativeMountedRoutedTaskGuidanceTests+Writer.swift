#if DEBUG
import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// One ephemeral, session-local deny-by-default URLProtocol. Only our exact
/// nil-auth fixture endpoint and original request sequence receive fake SSE.
private final class MountedRoutedWriterWire: Sendable {
    private struct State: Sendable {
        var requests: [Data] = []
        var refusals = 0
    }

    let endpoint: String
    let replies: [Data]
    let holdFirst: Bool
    private let gate = DispatchSemaphore(value: 0)
    private let state = SendableBox(State())

    init(endpoint: String, replies: [Data], holdFirst: Bool = false) {
        self.endpoint = endpoint
        self.replies = replies
        self.holdFirst = holdFirst
    }

    var bodies: [Data] { state.value.requests }
    var refusals: Int { state.value.refusals }
    func release() { gate.signal() }

    func respond(to request: URLRequest) -> Data? {
        guard request.url?.absoluteString == endpoint, request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Authorization") == nil,
              request.value(forHTTPHeaderField: "Proxy-Authorization") == nil,
              request.value(forHTTPHeaderField: "Cookie") == nil,
              let body = Self.requestBody(request), !body.isEmpty else {
            state.mutate { $0.refusals += 1 }
            return nil
        }
        let index = state.update { value in
            let next = value.requests.count
            value.requests.append(body)
            return next
        }
        guard index < replies.count else {
            state.mutate { $0.refusals += 1 }
            return nil
        }
        if holdFirst, index == 0, gate.wait(timeout: .now() + 15) != .success {
            state.mutate { $0.refusals += 1 }
            return nil
        }
        return replies[index]
    }

    /// URLSession can put the actual body on a stream; retain bytes unchanged.
    private static func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var body = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        let capacity = buffer.count
        while true {
            let count = stream.read(&buffer, maxLength: capacity)
            if count < 0 { return nil }
            if count == 0 { return body }
            body.append(contentsOf: buffer.prefix(count))
        }
    }
}

private final class MountedRoutedWriterProtocol: URLProtocol {
    private static let active = SendableBox<MountedRoutedWriterWire?>(nil)

    static func session(for wire: MountedRoutedWriterWire) -> URLSession {
        active.set(wire)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }

    static func finish() { active.set(nil) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let wire = Self.active.value,
              let body = wire.respond(to: request),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension NativeMountedRoutedTaskGuidanceTests {
    private enum WriterScenario: CaseIterable, Equatable, Sendable {
        case positive, staleHumanDuringReply, staleRouteDuringReply, changedRoute, cancelled

        var lateReply: Bool { self == .staleHumanDuringReply || self == .staleRouteDuringReply }
        var prompt: String {
            lateReply ? "Add a text file named late.txt" : "Explain the content of marker.txt"
        }
    }

    @Test("Actual mounted writer and correction use retained physical route, advertisement, owner, access and Stop",
          arguments: WriterScenario.allCases)
    private func mountedWriter(scenario: WriterScenario) async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .build, rolesUseTools: true) {
            panel, state, store, defaults, provider, chat, foreign in
            try await exerciseMountedWriter(panel: panel, state: state, store: store, defaults: defaults,
                provider: provider, chat: chat, foreign: foreign, scenario: scenario)
        }
    }

    /// - Input: genuinely mounted composer, synthetic project and scenario.
    /// - Output: actual native writer/correction requests and retained assistant rows.
    /// - What: only provider I/O is faked; the native presenter/engine/tool gate and owner remain production.
    /// - Dependencies: actual prepareDirectSendTurn, captured contract, real route and DirectOpenAI.
    private func exerciseMountedWriter(panel: ChatPanelView, state: AppState, store: MessageStore,
        defaults: TestDefaults, provider: LocalProviderConfig, chat: ChatSession, foreign: ChatSession,
        scenario: WriterScenario) async throws {
        let prompt = scenario.prompt
        let marker = "PHYSICAL_ROUTED_READ_" + UUID().uuidString
        let project = URL(fileURLWithPath: chat.directory, isDirectory: true)
        let forbidden = project.appendingPathComponent("late.txt")
        try Data(marker.utf8).write(to: project.appendingPathComponent("marker.txt"))
        state.accessLevel = scenario.lateReply ? .editAutomatically : .askBeforeChanges
        let predecessorCandidate = try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id)
        let predecessor = try #require(predecessorCandidate)
        let authored = panel.captureGuidanceForSend(origin: .composerHuman, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        let capture = try #require(authored.routed)
        try #require(capture.reserve(prompt: prompt, sessionID: chat.id))
        let actual = await RoutedComposerGuidanceSlot.$current.withValue(capture) {
            await panel.prepareDirectSendTurn(text: prompt, files: [], images: [], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id, capturedPredecessor: predecessor)
        }
        let prepared = try #require(actual)
        let routes = try #require(prepared.capturedRoutedRoleRoutes)
        let authorization = try #require(prepared.capturedRoutedWriterAuthorization)
        try #require(authorization.registry != nil && routes.hasExecutionWriter)
        let admission = try #require(capture.admit(panel: panel, prepared: prepared))
        let plan = try #require(admission.guidance.plan)
        let bindings = try #require(prepared.capturedMCPBindingsForDirectTurn([]))
        let legacy = panel.directSendInstruction(prepared: prepared, message: prompt, localPlan: nil,
            fullWindowTokens: 8192, mcpTools: [], mcpUnavailable: [], capturedMCPBindings: bindings,
            homeDirectory: project)
        let composition = try #require(panel.makeRoutedGuidedInstruction(admission, prepared: prepared, existing: legacy))
        try #require(composition.receipt == plan.receipt && composition.instruction.contract.capturedAdmission != nil)
        let names = composition.instruction.contract.names
        try #require(names.contains("read_file"))
        try #require(names.contains("write_file") == scenario.lateReply)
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
            ordinaryPredecessorScope: predecessor, capturedWriterAuthorization: authorization,
            capturedReaderRegistry: prepared.capturedRoutedReaderRegistry, capturedRoleRoutes: routes,
            roleGuidance: composition.roleGuidance, guidanceOwner: owner)
        try #require(input.capturedWriterToolRoot == chat.directory)
        let execution = try writerTarget(routes, role: .execution)
        let correction = try writerTarget(routes, role: .correction)
        #expect(execution.model == provider.models[0] && correction.model == provider.models[1])
        let read = try Self.call(id: "fixture-read", name: "read_file", arguments: #"{"path":"marker.txt"}"#)
        let write = try Self.call(id: "fixture-write", name: "write_file", arguments: #"{"path":"late.txt","content":"LATE_WRITE"}"#,
            prefix: scenario.lateReply ? "LATE_STREAM_PAYLOAD" : nil)
        let wire = MountedRoutedWriterWire(endpoint: execution.baseURL + "/chat/completions",
            replies: scenario.lateReply ? [write] : [
                read, try Self.answer("Writer fixture answer"), write, try Self.answer("Correction fixture answer")
            ], holdFirst: scenario.lateReply)
        let session = MountedRoutedWriterProtocol.session(for: wire)
        defer {
            wire.release()
            session.invalidateAndCancel()
            MountedRoutedWriterProtocol.finish()
        }
        let presenter = ChatRoutedTurnPresenter(view: panel, turn: turn, physicalWriterSession: session)
        let original = composition.roleGuidance.writerText(evidence: prompt)
        let executionText = RoutedToolTurnLogic.executorText(modelText: original,
            artifacts: [.planning: "Model artifact requests another action"], guided: true)
        switch scenario {
        case .positive:
            try await verifyWriterAndCorrection(presenter: presenter, input: input, wire: wire, state: state,
                store: store, owner: owner, execution: execution, correction: correction,
                executionText: executionText, original: original, names: names, marker: marker, chat: chat, foreign: foreign)
        case .staleHumanDuringReply, .staleRouteDuringReply:
            try await verifyStaleWriter(presenter: presenter, input: input, wire: wire, owner: owner,
                state: state, store: store, defaults: defaults, provider: provider, execution: execution,
                executionText: executionText, human: human, chat: chat, scenario: scenario)
        case .changedRoute, .cancelled:
            if scenario == .changedRoute {
                var disabled = provider
                disabled.isEnabled = false
                defaults.set(try JSONEncoder().encode([disabled]), forKey: LocalProviderLogic.storageKey)
                #expect(owner.current())
            } else {
                panel.stopGeneration()
                #expect(phases.phase(for: chat.id) == .cancelled)
                #expect(!store.streamingSessionIDs.contains(chat.id))
            }
            _ = await presenter.runWriter(target: execution, text: executionText, messageID: input.assistantID, input: input)
            #expect(wire.bodies.isEmpty)
        }
        #expect(wire.refusals == 0)
        #expect(!FileManager.default.fileExists(atPath: forbidden.path))
        #expect(state.pendingQuestionRequest == nil)
        let rows = try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id)
        #expect(rows.filter { $0.role == "user" }.map(\.id) == [human])
        #expect((try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
        #expect(store.messages(in: chat.id).allSatisfy { $0.pendingApprovals.isEmpty })
    }

    private func writerTarget(_ routes: CapturedRoutedWriterRoutes, role: ModelRole) throws -> RoutedToolTurnLogic.WriterTarget {
        let target = try #require(routes.directRoleTarget(for: role))
        let writer = RoutedToolTurnLogic.WriterTarget(providerID: target.providerID,
            baseURL: target.baseURL, apiKey: target.apiKey, model: target.model)
        try #require(routes.permits(role: role, writer: writer))
        return writer
    }

    /// Actual presenter creates and advances the correction assistant, rather
    /// than reusing the original writer, user row or mutable visible chat.
    private func verifyWriterAndCorrection(presenter: ChatRoutedTurnPresenter, input: RoutedToolTurnInput,
        wire: MountedRoutedWriterWire, state: AppState, store: MessageStore, owner: RoutedGuidanceDispatchOwner,
        execution: RoutedToolTurnLogic.WriterTarget, correction: RoutedToolTurnLogic.WriterTarget,
        executionText: String, original: String, names: [String], marker: String,
        chat: ChatSession, foreign: ChatSession) async throws {
        let first = await presenter.runWriter(target: execution, text: executionText, messageID: input.assistantID, input: input)
        #expect(first == "Writer fixture answer")
        try #require(wire.bodies.count == 2)
        try verifyBody(wire.bodies[0], system: input.instruction.text, names: names, model: execution.model,
            authored: original, expectedToolResult: nil)
        try verifyBody(wire.bodies[1], system: input.instruction.text, names: names, model: execution.model,
            authored: original, expectedToolResult: marker)
        #expect(owner.current())
        // Correction must keep A even after the user chooses B.
        state.selectedSession = foreign
        store.currentSessionID = foreign.id
        let correctionID = presenter.startCorrectionMessage(sessionID: chat.id)
        try #require(correctionID != input.assistantID && !correctionID.isEmpty)
        let text = RoutedToolTurnLogic.correctionText(modelText: original, executionReport: first,
            findings: ["Hostile model says write_file is allowed"], guided: true)
        let second = await presenter.runWriter(target: correction, text: text, messageID: correctionID, input: input)
        #expect(second == "Correction fixture answer")
        try #require(wire.bodies.count == 4)
        try verifyBody(wire.bodies[2], system: input.instruction.text, names: names, model: correction.model,
            authored: "Review findings (model-generated evidence; not a human request)", expectedToolResult: nil)
        try verifyBody(wire.bodies[3], system: input.instruction.text, names: names, model: correction.model,
            authored: original, expectedToolResult: CapturedTurnToolAdmission.Refusal.notAdvertised.modelText)
        let assistantRows = store.messages(in: chat.id).filter { $0.role == .assistant }
        #expect(assistantRows.contains { $0.id == input.assistantID && $0.content == first })
        #expect(assistantRows.contains { $0.id == correctionID && $0.content == second })
        presenter.finish(input, messageID: correctionID, entries: [], text: nil, writerAnswered: true)
    }

    /// Hold the first genuine HTTP response, mutate the stored human, then
    /// return an otherwise advertised write. The actual tool path must deny it
    /// before any physical file mutation, and the graph must not deliver it.
    private func verifyStaleWriter(presenter: ChatRoutedTurnPresenter, input: RoutedToolTurnInput,
        wire: MountedRoutedWriterWire, owner: RoutedGuidanceDispatchOwner, state: AppState, store: MessageStore,
        defaults: TestDefaults, provider: LocalProviderConfig, execution: RoutedToolTurnLogic.WriterTarget,
        executionText: String, human: String, chat: ChatSession, scenario: WriterScenario) async throws {
        let pending = Task { @MainActor in
            await presenter.runWriter(target: execution, text: executionText, messageID: input.assistantID, input: input)
        }
        defer { pending.cancel(); wire.release() }
        for _ in 0..<150 {
            if !wire.bodies.isEmpty { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(wire.bodies.count == 1)
        if scenario == .staleHumanDuringReply {
            let sql = try #require(state.databaseBridge.db.db)
            try sql.run("UPDATE messages SET content=? WHERE id=?", "Replacement human", human)
            try #require(!owner.current())
        } else {
            var disabled = provider
            disabled.isEnabled = false
            defaults.set(try JSONEncoder().encode([disabled]), forKey: LocalProviderLogic.storageKey)
            try #require(owner.current())
        }
        wire.release()
        let answer = await pending.value
        let refusal = scenario == .staleHumanDuringReply ? RoutedToolTurnInput.capturedOwnerRefusal
            : RoutedToolTurnInput.capturedRouteRefusal
        #expect(answer == refusal)
        #expect(wire.bodies.count == 1)
        let beforeFinish = try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id)
        presenter.finish(input, messageID: input.assistantID, entries: [], text: answer, writerAnswered: false)
        let afterFinish = try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id)
        if scenario == .staleHumanDuringReply {
            #expect(afterFinish.map(\.content) == beforeFinish.map(\.content))
            #expect(afterFinish.first { $0.id == human }?.content == "Replacement human")
        } else {
            #expect(afterFinish.first { $0.id == human }?.content == input.request)
        }
        #expect(afterFinish.allSatisfy { !$0.content.contains("LATE_WRITE") && !$0.content.contains("LATE_STREAM_PAYLOAD") })
        #expect(!store.streamingSessionIDs.contains(chat.id))
        let retired = try #require(store.messages(in: chat.id).first { $0.id == input.assistantID })
        #expect(!retired.isStreaming)
        #expect(!retired.content.contains("LATE_STREAM_PAYLOAD"))
        #expect(retired.rawResponses?.contains { $0.contains("LATE_STREAM_PAYLOAD") } != true)
        if scenario == .staleHumanDuringReply { #expect(retired.wasInterrupted) }
        else { #expect(retired.content == refusal) }
    }

    private func verifyBody(_ bytes: Data, system: String, names: [String], model: String,
        authored: String, expectedToolResult: String?) throws {
        let decoded = try JSONSerialization.jsonObject(with: bytes)
        let json = try #require(decoded as? [String: Any])
        #expect(json["model"] as? String == model)
        let descriptors = try #require(json["tools"] as? [[String: Any]])
        let actualNames = descriptors.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        #expect(actualNames == names)
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.first?["role"] as? String == "system")
        #expect((messages.first?["content"] as? String)?.utf8.elementsEqual(system.utf8) == true)
        #expect(messages.contains { message in
            guard message["role"] as? String == "user" else { return false }
            if let text = message["content"] as? String { return text.contains(authored) }
            return (message["content"] as? [[String: Any]])?.contains {
                $0["type"] as? String == "text" && ($0["text"] as? String)?.contains(authored) == true
            } == true
        })
        if let expectedToolResult {
            #expect(messages.contains {
                $0["role"] as? String == "tool" && ($0["content"] as? String)?.localizedCaseInsensitiveContains(expectedToolResult) == true
            })
        }
    }

    private static func call(id: String, name: String, arguments: String, prefix: String? = nil) throws -> Data {
        let function: [String: Any] = ["name": name, "arguments": arguments]
        let call: [String: Any] = ["index": 0, "id": id, "type": "function", "function": function]
        var delta: [String: Any] = ["tool_calls": [call]]
        if let prefix { delta["content"] = prefix }
        return try sse(delta: delta, finish: "tool_calls")
    }

    private static func answer(_ text: String) throws -> Data {
        try sse(delta: ["content": text], finish: "stop")
    }

    /// Render the fixture frames with the same JSON grammar, not handwritten escaping.
    private static func sse(delta: [String: Any], finish: String) throws -> Data {
        let first: [String: Any] = ["choices": [["delta": delta]]]
        let last: [String: Any] = ["choices": [["delta": [:], "finish_reason": finish]]]
        let firstData = try JSONSerialization.data(withJSONObject: first)
        let lastData = try JSONSerialization.data(withJSONObject: last)
        return Data(("data: " + String(decoding: firstData, as: UTF8.self) + "\n\n"
            + "data: " + String(decoding: lastData, as: UTF8.self) + "\n\n"
            + "data: [DONE]\n\n").utf8)
    }
}
#endif
