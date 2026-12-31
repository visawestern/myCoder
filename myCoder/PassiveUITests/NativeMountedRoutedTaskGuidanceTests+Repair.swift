#if DEBUG
import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
import MyCoderTestSupport
@testable import MyCoderUI

/// Separately injected repair POST; never uses URLSession or the writer's fake route.
private actor MountedRoutedRepairWire {
    let hold: Bool
    private(set) var requests: [URLRequest] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    init(hold: Bool) { self.hold = hold }

    func post(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        if hold && !released { await withCheckedContinuation { continuation = $0 } }
        let payload = Data(#"{"choices":[{"message":{"tool_calls":[{"function":{"name":"read_file","arguments":"{\"path\":\"marker.txt\"}"}}]}}]}"#.utf8)
        let url = try #require(request.url)
        return (payload, try #require(HTTPURLResponse(url: url, statusCode: 200,
            httpVersion: "HTTP/1.1", headerFields: nil)))
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

extension NativeMountedRoutedTaskGuidanceTests {
    private enum RepairScenario: CaseIterable, Equatable, Sendable {
        case positive, originallyMissing, originallyDisabled, changedBefore, changedDuring, humanChangedDuring, stoppedDuring
        var held: Bool { self == .changedDuring || self == .humanChangedDuring || self == .stoppedDuring }
        var expectsPost: Bool { self == .positive || held }
    }

    @Test("Actual mounted text writer repairs only with its original explicit role and never last host feedback",
          arguments: RepairScenario.allCases)
    private func mountedRepair(scenario: RepairScenario) async throws {
        try await withMountedRoutedFixture(language: .english, agentMode: .build, rolesUseTools: true) {
            panel, state, store, defaults, provider, chat, foreign in
            try await exerciseMountedRepair(panel: panel, state: state, store: store, defaults: defaults,
                writer: provider, chat: chat, foreign: foreign, scenario: scenario)
        }
    }

    /// Genuine mounted owner and actual writer engine, but no live provider,
    /// external memory, browser or ordinary user settings.
    private func exerciseMountedRepair(panel: ChatPanelView, state: AppState, store: MessageStore,
        defaults: TestDefaults, writer: LocalProviderConfig, chat: ChatSession, foreign: ChatSession,
        scenario: RepairScenario) async throws {
        let prompt = "Explain the content of marker.txt"
        let marker = "ACTUAL_REPAIR_READ_" + UUID().uuidString
        let root = URL(fileURLWithPath: chat.directory, isDirectory: true)
        try Data(marker.utf8).write(to: root.appendingPathComponent("marker.txt"))
        state.accessLevel = .askBeforeChanges
        let repair = LocalProviderConfig(id: "repair-" + UUID().uuidString, kind: .strata,
            host: "127.0.0.1", port: 2, models: ["synthetic-tool-call-role"])
        defaults.set(try JSONEncoder().encode([writer, repair]), forKey: LocalProviderLogic.storageKey)
        // A real reported capability, not a forced test-only engine dialect.
        state.serverProviders = [.init(id: writer.id, name: "Fixture text model", models: [
            writer.models[0]: .init(id: writer.models[0], capabilities: .init(toolcall: false))
        ])]
        try #require(!ProviderCapabilityGates.canUseTools(modelID: writer.models[0], providerID: writer.id,
            providers: state.serverProviders, customProviders: state.customProviders))
        var routing = state.modelRoutingConfiguration
        if scenario != .originallyMissing {
            routing.assignments[.toolCall] = .init(providerID: repair.id, modelID: repair.models[0])
        }
        if scenario == .originallyDisabled { routing.enabledRoles = Set(ModelRole.allCases).subtracting([.toolCall]) }
        state.modelRoutingConfiguration = routing
        state.modelRoutingStore.saveChat(routing, sessionID: chat.id)
        let predecessor = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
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
        let admission = try #require(capture.admit(panel: panel, prepared: prepared))
        let bindings = try #require(prepared.capturedMCPBindingsForDirectTurn([]))
        let legacy = panel.directSendInstruction(prepared: prepared, message: prompt, localPlan: nil,
            fullWindowTokens: 8192, mcpTools: [], mcpUnavailable: [], capturedMCPBindings: bindings, homeDirectory: root)
        let composition = try #require(panel.makeRoutedGuidedInstruction(admission, prepared: prepared, existing: legacy))
        try #require(composition.instruction.contract.capturedAdmission != nil)
        try #require(composition.instruction.contract.names.contains("read_file"))
        #expect((routes.toolCallRepairRoute != nil) == (scenario != .originallyMissing && scenario != .originallyDisabled))
        let human = try #require(prepared.appendedUserMessageID)
        let turn = state.beginGeneration(sessionID: chat.id, assistantID: prepared.assistantID, awaitingDispatch: false)
        let phases = state.environment.turnPhases
        defer {
            if let current = phases.turn(for: chat.id), phases.isActive(current) { _ = state.endGeneration(current, phase: .cancelled) }
        }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        let owner = try #require(admission.dispatchOwner(state: state))
        // A routed model envelope is not the original stored human request.
        let modelEnvelope = "COMPILED_CONTEXT_FIXTURE\n" + prompt
        let input = RoutedToolTurnInput(assistantID: prepared.assistantID, sendSessionID: chat.id,
            request: modelEnvelope, modelText: prompt, files: [], images: [], preparation: .init(modelText: prompt, status: .disabled),
            instruction: composition.instruction, agentMode: .build, isProjectlessTurn: false,
            ordinaryPredecessorScope: predecessor, capturedWriterAuthorization: authorization,
            capturedReaderRegistry: prepared.capturedRoutedReaderRegistry, capturedRoleRoutes: routes,
            roleGuidance: composition.roleGuidance, guidanceOwner: owner)
        let target = try #require(routes.directRoleTarget(for: .execution))
        let writerTarget = RoutedToolTurnLogic.WriterTarget(providerID: target.providerID, baseURL: target.baseURL,
            apiKey: target.apiKey, model: target.model)
        try #require(routes.permits(role: .execution, writer: writerTarget))
        let evidence = "I will read the marker file."
        let partial = "Preliminary text. "
        let stitched = StreamContinuationLogic.stitch(existing: partial, continuation: evidence)
        try #require(ToolCallRoleClient.shouldAsk(response: stitched))
        // First response is cut at the output limit: the engine appends its own
        // continuation message, then the second writer response needs repair.
        let writerWire = MountedRoutedWriterWire(endpoint: target.baseURL + "/chat/completions",
            replies: [try Self.repairSSE(partial, finish: "length"), try Self.repairSSE(evidence),
                      try Self.repairSSE("Writer fixture final")])
        let repairWire = MountedRoutedRepairWire(hold: scenario.held)
        let writerSession = MountedRoutedWriterProtocol.session(for: writerWire)
        defer { writerSession.invalidateAndCancel(); MountedRoutedWriterProtocol.finish() }
        let presenter = ChatRoutedTurnPresenter(view: panel, turn: turn, physicalWriterSession: writerSession,
            physicalRepairPost: { request in try await repairWire.post(request) })
        if scenario == .changedBefore { disableRepair(routing, state: state, chat: chat) }
        // A later selected foreign chat must not retarget either role.
        if scenario == .positive {
            state.selectedSession = foreign
            store.currentSessionID = foreign.id
        }
        let text = composition.roleGuidance.writerText(evidence: prompt)
        let pending = Task { @MainActor in
            await presenter.runWriter(target: writerTarget, text: text, messageID: input.assistantID, input: input)
        }
        defer { pending.cancel(); Task { await repairWire.release() } }
        if scenario.held {
            for _ in 0..<100 {
                if !(await repairWire.requests).isEmpty { break }
                try await Task.sleep(for: .milliseconds(30))
            }
            try #require(await repairWire.requests.count == 1)
            switch scenario {
            case .changedDuring: disableRepair(routing, state: state, chat: chat)
            case .humanChangedDuring:
                let sql = try #require(state.databaseBridge.db.db)
                try sql.run("UPDATE messages SET content=? WHERE id=?", "Replacement human", human)
                try #require(!owner.current())
            case .stoppedDuring: panel.stopGeneration()
            default: break
            }
            await repairWire.release()
        }
        let answer = await pending.value
        let repairs = await repairWire.requests
        #expect(repairs.count == (scenario.expectsPost ? 1 : 0))
        #expect(writerWire.refusals == 0)
        let writerBodies = writerWire.bodies
        try #require(writerBodies.count >= 2)
        let second = try #require(try JSONSerialization.jsonObject(with: writerBodies[1]) as? [String: Any])
        let history = try #require(second["messages"] as? [[String: Any]])
        #expect(history.last?["role"] as? String == "user")
        #expect(history.last?["content"] as? String == StreamContinuationLogic.continuationPrompt)
        if let first = repairs.first {
            let ownEndpoint = repair.apiBaseURL + "/v1/chat/completions"
            #expect(first.url?.absoluteString == ownEndpoint && first.httpMethod == "POST")
            #expect(first.value(forHTTPHeaderField: "Authorization") == nil)
            let body = try #require(first.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["model"] as? String == repair.models[0])
            let messages = try #require(json["messages"] as? [[String: String]])
            #expect(messages.last?["content"] == ToolCallRoleClient.prompt(userRequest: prompt, modelResponse: stitched))
            #expect(messages.allSatisfy { $0["content"]?.contains(StreamContinuationLogic.continuationPrompt) != true })
            #expect(messages.allSatisfy { $0["content"]?.contains("COMPILED_CONTEXT_FIXTURE") != true })
        }
        let journal = state.modelRouteJournalStore.entries(sessionID: chat.id).filter { $0.role == .toolCall }
        if scenario == .positive {
            #expect(answer.contains("Writer fixture final"))
            #expect(writerBodies.count == 3 && String(decoding: writerBodies[2], as: UTF8.self).contains(marker))
            #expect(journal.count == 1 && journal.first?.assignment.providerID == repair.id)
        } else {
            #expect(journal.isEmpty)
            #expect(writerBodies.allSatisfy { !String(decoding: $0, as: UTF8.self).contains(marker) })
        }
        presenter.finish(input, messageID: input.assistantID, entries: [], text: answer,
                         writerAnswered: scenario != .humanChangedDuring && scenario != .stoppedDuring)
        #expect((try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
        #expect(store.messages(in: chat.id).allSatisfy { $0.pendingApprovals.isEmpty })
    }

    private func disableRepair(_ routing: ModelRoutingConfiguration, state: AppState, chat: ChatSession) {
        var changed = routing
        changed.enabledRoles = Set(ModelRole.allCases).subtracting([.toolCall])
        state.modelRoutingStore.saveChat(changed, sessionID: chat.id)
    }

    private static func repairSSE(_ text: String, finish: String = "stop") throws -> Data {
        let first = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": text]]]])
        let last = try JSONSerialization.data(withJSONObject: ["choices": [["delta": [:], "finish_reason": finish]]])
        return Data(("data: " + String(decoding: first, as: UTF8.self) + "\n\ndata: " + String(decoding: last, as: UTF8.self)
            + "\n\ndata: [DONE]\n\n").utf8)
    }
}
#endif
