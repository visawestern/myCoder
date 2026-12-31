import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderServices

@MainActor
@Suite("Captured explicit tool repair engine adapter")
struct CapturedRoutedToolRepairerTests {
    private enum Availability: CaseIterable, Equatable, Sendable { case missing, disabled, enabled }
    private enum Loss: CaseIterable, Equatable, Sendable { case owner, role, endpoint, stop }
    private static let human = "Read marker.txt and explain it."
    private static let evidence = "I will read marker.txt."
    private static let unrelated = "Host validation feedback, not a human request."

    @MainActor private final class State {
        let defaults = TestDefaults("captured-routed-repair")
        let writer: LocalProviderConfig
        let repair: LocalProviderConfig
        var configuration: ModelRoutingConfiguration
        var providers: [LocalProviderConfig]
        var owner = true
        var journal: [TurnRouteJournalEntry] = []
        let stats = ToolCallRepairStats()

        init(_ availability: Availability = .enabled) {
            let writer = LocalProviderConfig(id: "writer", kind: .strata, host: "127.0.0.1", port: 1, models: ["writer-v1"])
            let repair = LocalProviderConfig(id: "repair", kind: .strata, host: "127.0.0.1", port: 2, models: ["repair-v1"])
            self.writer = writer
            self.repair = repair
            let assignment = ModelAssignment(providerID: repair.id, modelID: repair.models[0])
            configuration = .init(mode: .perRole,
                assignments: availability == .missing ? [:] : [.toolCall: assignment],
                enabledRoles: availability == .disabled ? [.execution] : nil, rolesUseTools: true)
            providers = [writer, repair]
        }

        var context: RoleTransportContext {
            .init(customProviders: [], localProviders: providers, serverProviders: [],
                serverConnected: false, serverPort: 1, agentMode: .build,
                requestDomain: .init(defaults: defaults, credentialLookup: { _ in nil },
                                     diagnostics: .init(isEnabled: { false }, log: { _ in })))
        }

        var routes: CapturedRoutedWriterRoutes {
            .init(configuration: configuration, primary: .init(providerID: writer.id, modelID: writer.models[0]), context: context)
        }

        func capture(_ route: CapturedRoutedToolRepairRoute) -> CapturedRoutedToolRepairFence {
            .init(route: route, observe: { self.owner ? (self.configuration, self.context) : nil })
        }

        func retire(_ loss: Loss) {
            switch loss {
            case .owner: owner = false
            case .role: configuration.enabledRoles = [.execution]
            case .endpoint: providers[1].port = 3
            case .stop: withUnsafeCurrentTask { $0?.cancel() }
            }
        }
    }

    private actor Wire {
        private(set) var requests: [URLRequest] = []
        let after: (@MainActor @Sendable () -> Void)?
        init(after: (@MainActor @Sendable () -> Void)? = nil) { self.after = after }
        func post(_ request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            await after?()
            let reply = Data(#"{"choices":[{"message":{"tool_calls":[{"function":{"name":"read_file","arguments":"{\"path\":\"marker.txt\"}"}}]}}]}"#.utf8)
            let url = try #require(request.url)
            return (reply, try #require(HTTPURLResponse(url: url, statusCode: 200,
                httpVersion: "HTTP/1.1", headerFields: nil)))
        }
    }

    private func repairer(state: State, fence: CapturedRoutedToolRepairFence, wire: Wire,
                          atStart: (@Sendable () async -> Void)? = nil) throws -> CapturedRoutedToolRepairer {
        let decision = HarnessDecision(intent: .other, profile: .full, modules: [.analysis], instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: "Synthetic", isGeneral: false, tools: [.readFile])
        let contract = TurnToolContract(decision: decision, message: Self.human,
            route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "writer-v1"),
            agentMode: .build, profile: nil, size: .large, goal: false, all: false, plannerUnavailable: false,
            mcpTools: [], capturedMCPBindings: [])
        let candidate = CapturedRoutedToolRepairer(fence: fence, contract: contract, originalHuman: Self.human,
            context: .init(sessionID: "parent", model: "writer-v1", turnID: "turn", language: .english,
                stats: state.stats, log: { _ in await atStart?() }),
            post: { try await wire.post($0) }, journal: { state.journal.append($0) })
        return try #require(candidate)
    }

    @Test("Only originally explicit and enabled repair roles exist", arguments: Availability.allCases)
    private func original(availability: Availability) {
        let state = State(availability)
        defer { state.defaults.removeDomain() }
        let route = state.routes.toolCallRepairRoute
        #expect((route != nil) == (availability == .enabled))
        if let route { #expect(route.target.providerID == state.repair.id && route.target.model == state.repair.models[0]) }
    }

    @Test("Actual engine adapter's repair wire uses original human, not last generated feedback")
    func positive() async throws {
        let state = State()
        defer { state.defaults.removeDomain() }
        let fence = state.capture(try #require(state.routes.toolCallRepairRoute))
        let wire = Wire()
        let adapter = try repairer(state: state, fence: fence, wire: wire)
        await adapter.turnStarted()
        let result = await adapter.repair(response: Self.evidence, finishReason: "stop",
            conversation: [DirectChatMessage(role: "user", content: Self.unrelated)])
        #expect(result.calls == [.init(name: "read_file", arguments: ["path": "marker.txt"])])
        let requests = await wire.requests
        try #require(requests.count == 1)
        #expect(requests[0].url?.absoluteString == "http://127.0.0.1:2/v1/chat/completions")
        let raw = try #require(requests[0].httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(json["model"] as? String == "repair-v1")
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages.last?["content"] == ToolCallRoleClient.prompt(userRequest: Self.human, modelResponse: Self.evidence))
        #expect(messages.allSatisfy { $0["content"]?.contains(Self.unrelated) != true })
        #expect(state.journal.count == 1 && state.journal.first?.assignment.providerID == state.repair.id)
        #expect(state.journal.first?.sessionID == "parent")
        #expect(await state.stats.turnsWithRepair(model: "writer-v1") == 1)
    }

    @Test("Stale before physical dispatch returns zero POST; stale during physical response is discarded",
          arguments: Loss.allCases, [false, true])
    private func retire(loss: Loss, during: Bool) async throws {
        let state = State()
        defer { state.defaults.removeDomain() }
        let fence = state.capture(try #require(state.routes.toolCallRepairRoute))
        let after: (@MainActor @Sendable () -> Void)?
        if during { after = { state.retire(loss) } } else { after = nil }
        let wire = Wire(after: after)
        let adapter = try repairer(state: state, fence: fence, wire: wire)
        let result = await Task { @MainActor in
            if !during { state.retire(loss) }
            return await adapter.repair(response: Self.evidence, finishReason: "stop",
                conversation: [DirectChatMessage(role: "user", content: Self.unrelated)])
        }.value
        #expect(result.calls.isEmpty && !result.timedOut)
        #expect(await wire.requests.count == (during ? 1 : 0))
        #expect(state.journal.isEmpty)
        #expect(!fence.isCurrent())
    }

    @Test("A retirement triggered by the console start callback cannot POST or count a repair")
    func retiredAtStart() async throws {
        let state = State()
        defer { state.defaults.removeDomain() }
        let fence = state.capture(try #require(state.routes.toolCallRepairRoute))
        let wire = Wire()
        let adapter = try repairer(state: state, fence: fence, wire: wire, atStart: {
            await MainActor.run { state.owner = false }
        })
        let result = await adapter.repair(response: Self.evidence, finishReason: "stop", conversation: [])
        #expect(result.calls.isEmpty && !result.timedOut)
        #expect(await wire.requests.isEmpty)
        #expect(state.journal.isEmpty)
        #expect(await state.stats.turnsWithRepair(model: "writer-v1") == 0)
    }
}
