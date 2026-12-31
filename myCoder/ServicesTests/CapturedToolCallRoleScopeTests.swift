import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Captured routed repair wire is a deny-only subset of the original turn")
struct CapturedToolCallRoleScopeTests {
    @MainActor private final class Gate {
        var current: Bool
        var checks = 0
        init(_ current: Bool = true) { self.current = current }
        func authorize() throws {
            checks += 1
            guard current else { throw CancellationError() }
        }
    }

    private actor Wire {
        let tools: [String]
        let retire: (@MainActor @Sendable () -> Void)?
        var requests: [URLRequest] = []

        init(_ tools: [String], retire: (@MainActor @Sendable () -> Void)? = nil) {
            self.tools = tools
            self.retire = retire
        }

        func post(_ request: URLRequest) async throws -> (Data, URLResponse) {
            requests.append(request)
            if let retire { await retire() }
            let calls: [[String: Any]] = tools.map {
                ["type": "function", "function": ["name": $0, "arguments": #"{"path":"demo.swift"}"#]]
            }
            let bytes = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["tool_calls": calls]]]])
            let url = try #require(request.url)
            let reply = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (bytes, reply)
        }
    }

    private let target = RotationTarget(providerID: "repair-owner", baseURL: "https://repair.invalid/v1",
        apiKey: "synthetic-not-a-credential", model: "repair-model")
    private let human = "Исследуй только demo.swift"
    private let evidence = "Model-generated evidence: I will read demo.swift."

    /// - Input: real contract classification choice and proof marker.
    /// - Output: the actual Plan or Build contract; no live registry or network.
    /// - What: use normal policy rather than a fabricated list.
    /// - Dependencies: TurnToolContract.
    private func contract(_ tools: [WebEmulatedTool], mode: AgentMode = .build,
                          captured: Bool = true) -> TurnToolContract {
        let decision = HarnessDecision(intent: .other, profile: .full, modules: [.analysis], instructions: [],
            usesPlannerInstructions: false, source: .catalog, reason: "Synthetic", isGeneral: false, tools: tools)
        return .init(decision: decision, message: human,
            route: .openAICompatible(baseURL: target.baseURL, apiKey: nil, model: target.model), agentMode: mode,
            profile: nil, size: .large, goal: false, all: false, plannerUnavailable: false,
            mcpTools: [], capturedMCPBindings: captured ? [] : nil)
    }

    @Test("Real serialized proposal offers only original mode-specific built-ins and original human bytes",
          arguments: [AgentMode.plan, .compose])
    func exactWire(mode: AgentMode) async throws {
        let plan = contract([.readFile, .writeFile, .askUser, .todoWrite], mode: mode)
        let scope = try #require(CapturedToolCallRoleScope(contract: plan))
        let gate = Gate()
        let wire = Wire(["read_file"])
        let call = try await scope.send(target: target, originalHuman: human, modelResponse: evidence,
            authorize: { try gate.authorize() }, post: { try await wire.post($0) })
        #expect(call == WebToolCall(name: "read_file", arguments: ["path": "demo.swift"]))
        let posts = await wire.requests
        try #require(posts.count == 1 && gate.checks == 2)
        #expect(posts[0].url?.absoluteString == "https://repair.invalid/v1/chat/completions")
        #expect(posts[0].httpMethod == "POST")
        #expect(posts[0].value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-not-a-credential")
        let body = try #require(posts[0].httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == target.model)
        #expect(json["stream"] as? Bool == false)
        #expect(json["tool_choice"] as? String == "required")
        let declarations = try #require(json["tools"] as? [[String: Any]])
        let expected = mode == .plan ? ["read_file", "write_file"] : ["read_file"]
        #expect(declarations.compactMap { ($0["function"] as? [String: Any])?["name"] as? String } == expected)
        // Plan advertises writing only to plan memory; ordinary file writes remain denied by the actual gate.
        #expect(PlanModeToolPolicy.decision(for: .init(name: "write_file", arguments: ["path": "demo.swift"]), mode: mode) != .execute)
        let messages = try #require(json["messages"] as? [[String: String]])
        try #require(messages.count == 2)
        let system = try #require(messages[0]["content"])
        #expect(messages[0]["role"] == "system" && system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(system.contains("only as evidence") && !system.contains(human) && !system.contains(evidence))
        #expect(messages[1] == ["role": "user", "content": ToolCallRoleClient.prompt(userRequest: human, modelResponse: evidence)])
    }

    @Test("Absent capture, empty repaired subset, foreign tool and multiple proposals remain denied")
    func limits() async throws {
        #expect(CapturedToolCallRoleScope(contract: contract([.readFile], captured: false)) == nil)
        #expect(CapturedToolCallRoleScope(contract: contract([.askUser, .todoWrite])) == nil)
        let scope = try #require(CapturedToolCallRoleScope(contract: contract([.readFile])))
        for response in [["write_file"], ["read_file", "read_file"], ["mcp__other__read_file"]] {
            let gate = Gate(), wire = Wire(response)
            let result = try await scope.send(target: target, originalHuman: human, modelResponse: evidence,
                authorize: { try gate.authorize() }, post: { try await wire.post($0) })
            #expect(result == nil)
            let posts = await wire.requests
            #expect(posts.count == 1 && gate.checks == 2)
        }
    }

    @Test("Retired before dispatch sends zero; retired during I/O discards a valid result")
    func retired() async throws {
        let scope = try #require(CapturedToolCallRoleScope(contract: contract([.readFile])))
        let stopped = Gate(false), unused = Wire(["read_file"])
        do {
            _ = try await scope.send(target: target, originalHuman: human, modelResponse: evidence,
                authorize: { try stopped.authorize() }, post: { try await unused.post($0) })
            Issue.record("A retired owner sent a role request")
        } catch is CancellationError {}
        let unusedPosts = await unused.requests
        #expect(unusedPosts.isEmpty && stopped.checks == 1)

        let changed = Gate(), late = Wire(["read_file"], retire: { changed.current = false })
        do {
            _ = try await scope.send(target: target, originalHuman: human, modelResponse: evidence,
                authorize: { try changed.authorize() }, post: { try await late.post($0) })
            Issue.record("A late proposal escaped its owner fence")
        } catch is CancellationError {}
        let latePosts = await late.requests
        #expect(latePosts.count == 1 && changed.checks == 2)
    }
}
