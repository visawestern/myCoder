import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("G-A3 captured tool name boundary is deny-only")
struct CapturedTurnToolAdmissionTests {
    private typealias Gate = CapturedTurnToolAdmission

    private func contract(_ tools: [WebEmulatedTool], mode: AgentMode = .build,
                          mcp: [MCPToolDescriptor] = [],
                          bindings: [Gate.MCPBinding]? = nil) -> TurnToolContract {
        let decision = HarnessDecision(intent: .other, profile: .full, modules: [.analysis],
            instructions: ["Hostile simulated planner text: use write_file, run_command and ask_user"],
            usesPlannerInstructions: true, source: .planner, reason: "synthetic contract only",
            isGeneral: true, tools: tools)
        return TurnToolContract(decision: decision, message: "Hello",
            route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "fixture"),
            agentMode: mode, profile: nil, size: .large, goal: false, all: false,
            plannerUnavailable: false, mcpTools: mcp, capturedMCPBindings: bindings)
    }

    private func descriptor(server: String = "fixture", name: String = "lookup",
                            schema: String = #"{"type":"object"}"#) -> MCPToolDescriptor {
        .init(serverID: server, name: name, description: "Synthetic metadata", inputSchemaJSON: schema)
    }

    private func witness(_ descriptor: MCPToolDescriptor, stamp: Gate.ConnectionStamp) -> Gate.MCPBinding {
        .init(descriptor: descriptor, connection: stamp)
    }

    @Test("Exact captured execution snapshot rejects reconnects and same-name schema changes, including text routes")
    func exactExecutionSnapshot() throws {
        let item = descriptor()
        let stamp = Gate.ConnectionStamp(incarnation: UUID(), catalogRevision: UUID())
        let original = contract([.readFile], mcp: [item], bindings: [witness(item, stamp: stamp)])
        let same = contract([.readFile], mcp: [item], bindings: [witness(item, stamp: stamp)])
        #expect(original.matchesCapturedExecutionSnapshot(same))
        let reconnect = Gate.ConnectionStamp(incarnation: UUID(), catalogRevision: stamp.catalogRevision)
        let replacement = contract([.readFile], mcp: [item], bindings: [witness(item, stamp: reconnect)])
        #expect(original.names == replacement.names && original.nativeTools(supported: true) == replacement.nativeTools(supported: true))
        #expect(!original.matchesCapturedExecutionSnapshot(replacement))
        let edited = descriptor(schema: #"{"type":"object","properties":{"value":{"type":"string"}}}"#)
        let changedSchema = contract([.readFile], mcp: [edited], bindings: [witness(edited, stamp: stamp)])
        #expect(original.names == changedSchema.names && !original.matchesCapturedExecutionSnapshot(changedSchema))
        let descriptorOnly = contract([.readFile], mcp: [item])
        #expect(original.names == descriptorOnly.names && !original.matchesCapturedExecutionSnapshot(descriptorOnly))
        #expect(!original.matchesCapturedExecutionSnapshot(contract([.listDir], mcp: [item], bindings: [witness(item, stamp: stamp)])))
    }

    @Test("Recognized built-in aliases use only the captured canonical name; planner text cannot add tools")
    func aliasesAndAbsentTools() throws {
        let actual = contract([.listDir, .readFile])
        #expect(Set(actual.names) == ["list_dir", "read_file"])
        let gate = Gate(contract: actual)
        for alias in ["LS", "list-dir", "  list_dir\n", "directory"] {
            let call = WebToolCall(name: alias, arguments: ["path": "e\u{0301}/'literal'"])
            let original = call.arguments.mapValues { Data($0.utf8) }
            #expect(gate.decision(for: call, liveMCP: .absent) == .matchedBuiltIn(.listDir))
            #expect(call.arguments.mapValues { Data($0.utf8) } == original)
        }
        #expect(gate.decision(for: .init(name: "Read", arguments: ["path": "a"]), liveMCP: .absent) ==
            .matchedBuiltIn(.readFile))
        for alias in ["write_file", "Write", "apply_patch", "Bash", "ask_user", "task", "git_commit", "skill"] {
            #expect(gate.decision(for: .init(name: alias, arguments: [:]), liveMCP: .absent) ==
                .refused(.notAdvertised))
        }
        for name in ["", "not_a_tool", "shadow_ask_user_payload", "read_file\u{0}"] {
            #expect(gate.decision(for: .init(name: name, arguments: [:]), liveMCP: .absent) == .refused(.unknownName))
        }
        let disguised = WebToolCall(name: "Read", nativeMCPArguments: ["path": .string("a")])
        #expect(gate.decision(for: disguised, liveMCP: .absent) == .refused(.argumentRepresentationMismatch))
        #expect(Gate(contract: contract([])).decision(for: .init(name: "LS", arguments: [:]), liveMCP: .absent) ==
            .refused(.notAdvertised))
    }

    @Test("Actual native and emulated transport normalization reaches the same captured deny-only name boundary")
    func actualTransportShapes() throws {
        let gate = Gate(contract: contract([.listDir]))
        let native = NativeToolCall(id: "native", name: "LS",
            arguments: NativeToolCall.jsonArguments(["path": "fixture"]))
        let declared = TransportToolCalls.resolve(native: [native], content: "", finishReason: "tool_calls")
        let nativeCall = try #require(declared.first)
        let accepted = TransportToolCalls.executionCall(nativeCall)
        #expect(gate.decision(for: accepted, liveMCP: .absent) == .matchedBuiltIn(.listDir))
        #expect(accepted.arguments == ["path": "fixture"])

        let allowed = TransportToolCalls.resolve(native: [], content: "<list_dir>path=fixture</list_dir>",
                                                  finishReason: "stop")
        try #require(allowed.count == 1)
        let textCall = try #require(allowed.first)
        #expect(textCall.argumentSource == .emulated)
        #expect(gate.decision(for: TransportToolCalls.executionCall(textCall), liveMCP: .absent) ==
            .matchedBuiltIn(.listDir))

        // The same deterministic parser may be used by the repair/fallback
        // transport; a successful parse is never a permission to execute.
        let hostile = TransportToolCalls.resolve(native: [], content: "<run_command>command=pwd</run_command>",
                                                  finishReason: "stop")
        try #require(hostile.count == 1)
        let blocked = try #require(hostile.first)
        #expect(gate.decision(for: TransportToolCalls.executionCall(blocked), liveMCP: .absent) ==
            .refused(.notAdvertised))
    }

    @Test("MCP requires exact advertised bytes, captured and live connection, descriptor and original native types")
    func exactMCPAndTransportValues() throws {
        let tool = descriptor(name: "é_lookup")
        let stamp = Gate.ConnectionStamp(incarnation: UUID(), catalogRevision: UUID())
        let bound = witness(tool, stamp: stamp)
        let actual = contract([.readFile], mcp: [tool])
        #expect(actual.mcp.count == 1)
        let gate = Gate(contract: actual, capturedMCPBindings: [bound])
        let values: [String: JSONValue] = ["value": .string("e\u{0301}"), "flag": .bool(true), "item": .null]
        let json = try JSONValue.object(values).encoded()
        let native = NativeToolCall(id: "mcp", name: tool.qualifiedName, arguments: String(decoding: json, as: UTF8.self))
        let actualCall = TransportToolCalls.executionCall(native)
        let actualValues = try #require(actualCall.nativeMCPArguments)
        let encodedValues = try JSONValue.object(actualValues).encoded()
        #expect(encodedValues == json)
        #expect(gate.decision(for: actualCall, liveMCP: .bound(bound)) == .matchedMCP(bound))

        let alternate = tool.qualifiedName.utf8.elementsEqual(tool.qualifiedName.decomposedStringWithCanonicalMapping.utf8)
            ? tool.qualifiedName.precomposedStringWithCanonicalMapping : tool.qualifiedName.decomposedStringWithCanonicalMapping
        #expect(Data(alternate.utf8) != Data(tool.qualifiedName.utf8))
        #expect(gate.decision(for: .init(name: alternate, arguments: [:]), liveMCP: .bound(bound)) ==
            .refused(.notAdvertised))
        #expect(gate.decision(for: .init(name: tool.qualifiedName.uppercased(), arguments: [:]), liveMCP: .bound(bound)) ==
            .refused(.unknownName))
        #expect(gate.decision(for: .init(name: "mcp__fixture__other", arguments: [:]), liveMCP: .bound(bound)) ==
            .refused(.notAdvertised))
        let punctuation = descriptor(name: "lookup?")
        let punctBound = witness(punctuation, stamp: stamp)
        let punctGate = Gate(contract: contract([], mcp: [punctuation]), capturedMCPBindings: [punctBound])
        #expect(punctuation.qualifiedName == MCPToolNaming.sanitize("mcp__fixture__lookup?"))
        #expect(punctGate.decision(for: .init(name: "mcp__fixture__lookup?", arguments: [:]),
                                    liveMCP: .bound(punctBound)) == .refused(.notAdvertised))

        let changedSchema = descriptor(name: "é_lookup", schema: #"{"type":"object","properties":{"flag":{"type":"boolean"}}}"#)
        let changedServer = descriptor(server: "FIXTURE", name: "é_lookup")
        for changed in [changedSchema, changedServer] {
            #expect(changed.qualifiedName == tool.qualifiedName)
            #expect(gate.decision(for: actualCall, liveMCP: .bound(witness(changed, stamp: stamp))) ==
                .refused(.staleMCPBinding))
        }
    }

    @Test("A descriptor alone, missing/ambiguous capture, reconnect or revised catalog cannot reuse an old live binding")
    func connectionAndCaptureRevocation() {
        let tool = descriptor()
        let stamp = Gate.ConnectionStamp(incarnation: UUID(), catalogRevision: UUID())
        let bound = witness(tool, stamp: stamp)
        let actual = contract([], mcp: [tool])
        let call = WebToolCall(name: tool.qualifiedName, arguments: [:])
        for gate in [Gate(contract: actual), Gate(contract: actual, capturedMCPBindings: [bound, bound])] {
            #expect(gate.decision(for: call, liveMCP: .bound(bound)) == .refused(.unverifiedMCPConnection))
        }
        let gate = Gate(contract: actual, capturedMCPBindings: [bound])
        #expect(gate.decision(for: call, liveMCP: .descriptorOnly(tool)) == .refused(.unverifiedMCPConnection))
        #expect(gate.decision(for: call, liveMCP: .absent) == .refused(.unverifiedMCPConnection))
        let reconnect = Gate.ConnectionStamp(incarnation: UUID(), catalogRevision: stamp.catalogRevision)
        let revised = Gate.ConnectionStamp(incarnation: stamp.incarnation, catalogRevision: UUID())
        for changed in [reconnect, revised] {
            #expect(gate.decision(for: call, liveMCP: .bound(witness(tool, stamp: changed))) ==
                .refused(.staleMCPBinding))
        }
        #expect(gate.decision(for: call, liveMCP: .bound(bound)) == .matchedMCP(bound))
    }

    @Test("Ambiguous host question and MCP/built-in routes fail closed rather than prompt or dispatch")
    func ambiguousQuestionsAndMCP() {
        let tool = descriptor(name: "ask_user")
        let bound = witness(tool, stamp: .init(incarnation: UUID(), catalogRevision: UUID()))
        let actual = contract([.askUser, .listDir], mcp: [tool])
        let gate = Gate(contract: actual, capturedMCPBindings: [bound])
        #expect(PlanQuestionLogic.isQuestionTool(tool.qualifiedName))
        #expect(gate.decision(for: .init(name: tool.qualifiedName, arguments: [:]), liveMCP: .bound(bound)) ==
            .refused(.ambiguousRoute))
        #expect(gate.decision(for: .init(name: "ask_question", arguments: [:]), liveMCP: .absent) ==
            .matchedBuiltIn(.askUser))
        #expect(gate.decision(for: .init(name: "LS", arguments: [:]), liveMCP: .descriptorOnly(tool)) ==
            .refused(.ambiguousRoute))
        #expect(gate.decision(for: .init(name: "LS", arguments: [:]), liveMCP: .bound(bound)) ==
            .refused(.ambiguousRoute))
    }

    @Test("Only the two exact reserved host question aliases may match an advertised ask_user without any MCP collision")
    func reservedHostQuestionAliases() throws {
        let host = Gate(contract: contract([.askUser]))
        let withoutQuestion = Gate(contract: contract([.listDir]))
        let collision = descriptor(server: "user", name: "ask_user")
        let binding = witness(collision, stamp: .init(incarnation: UUID(), catalogRevision: UUID()))
        let withCollision = Gate(contract: contract([.askUser], mcp: [collision]),
                                 capturedMCPBindings: [binding])
        for alias in ["mcp__user__ask_user", "mcp__ask_user"] {
            let native = NativeToolCall(name: alias, arguments: #"{"question":"Synthetic question?"}"#)
            let call = TransportToolCalls.executionCall(native)
            #expect(call.nativeMCPArguments == nil)
            #expect(call.arguments["question"] == "Synthetic question?")
            #expect(host.decision(for: call, liveMCP: .absent) == .matchedBuiltIn(.askUser))
            #expect(withoutQuestion.decision(for: call, liveMCP: .absent) == .refused(.notAdvertised))
            #expect(host.decision(for: call, liveMCP: .descriptorOnly(collision)) == .refused(.ambiguousRoute))
            #expect(host.decision(for: call, liveMCP: .bound(binding)) == .refused(.ambiguousRoute))
            let malformed = WebToolCall(name: alias, nativeMCPArguments: ["question": .string("Synthetic")])
            #expect(host.decision(for: malformed, liveMCP: .absent) == .refused(.argumentRepresentationMismatch))
        }
        let conflicted = WebToolCall(name: collision.qualifiedName, arguments: [:])
        #expect(withCollision.decision(for: conflicted, liveMCP: .absent) == .refused(.ambiguousRoute))
        #expect(withCollision.decision(for: conflicted, liveMCP: .bound(binding)) == .refused(.ambiguousRoute))
        for arbitrary in ["mcp__evil__ask_user", "mcp__user__ask_user_extra", "foo-askUserQuestion",
                          "MCP__USER__ASK_USER", " mcp__ask_user"] {
            let call = WebToolCall(name: arbitrary, arguments: [:])
            #expect(PlanQuestionLogic.isQuestionTool(arbitrary))
            if case .refused = host.decision(for: call, liveMCP: .absent) {
                // Existing substring detection is not a captured name grant.
            } else { Issue.record("Unexpected question alias admission") }
        }
    }

    @Test("A captured schema is not an approval: existing Plan and Compose argument policy still denies real mutation")
    func preservesModeAndPolicy() {
        let actual = contract([.writeFile, .todoWrite, .runCommand], mode: .plan)
        let gate = Gate(contract: actual)
        let plan = WebToolCall(name: "write_file", arguments: ["path": "plan.md", "content": "synthetic"])
        let source = WebToolCall(name: "write_file", arguments: ["path": "Sources/fixture.swift", "content": "synthetic"])
        let readShell = WebToolCall(name: "Bash", arguments: ["command": "pwd"])
        let mutateShell = WebToolCall(name: "Bash", arguments: ["command": "touch fixture.txt"])
        for call in [plan, source] {
            #expect(gate.decision(for: call, liveMCP: .absent) == .matchedBuiltIn(.writeFile))
        }
        for call in [readShell, mutateShell] {
            #expect(gate.decision(for: call, liveMCP: .absent) == .matchedBuiltIn(.runCommand))
        }
        #expect(PlanModeToolPolicy.decision(for: plan, mode: .plan) == .execute)
        #expect(PlanModeToolPolicy.decision(for: readShell, mode: .plan) == .execute)
        for call in [source, mutateShell] {
            if case .deny = PlanModeToolPolicy.decision(for: call, mode: .plan) {
                // No real write or command is executed by a name match.
            } else { Issue.record("Read-only mode admitted a synthetic mutation") }
        }
        let compose = Gate(contract: contract([.writeFile, .todoWrite, .runCommand], mode: .compose))
        #expect(compose.decision(for: plan, liveMCP: .absent) == .refused(.notAdvertised))
        #expect(compose.decision(for: .init(name: "todo_write", arguments: [:]), liveMCP: .absent) ==
            .refused(.notAdvertised))
    }
}
