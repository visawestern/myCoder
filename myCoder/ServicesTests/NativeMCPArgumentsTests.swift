import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Native MCP argument fidelity")
struct NativeMCPArgumentsTests {
    private let name = "mcp__fixture__echo"

    private class TextRuntime: MCPToolCalling {
        private(set) var textualCalls = 0
        private(set) var wire: JSONValue?

        func mcpDescriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor? { nil }

        func mcpCall(qualifiedName: String, arguments: [String: String]) throws -> String {
            textualCalls += 1
            record(MCPArguments.typedObject(from: arguments))
            return "legacy"
        }

        func record(_ arguments: [String: JSONValue]) {
            wire = MCPJSONRPC.requestObject(id: 1, method: "tools/call", params: [
                "name": "echo",
                "arguments": .object(arguments),
            ])
        }
    }

    private final class RecordingRuntime: MCPToolCalling {
        let text = TextRuntime()
        private(set) var nativeCalls = 0

        func mcpDescriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor? { nil }

        func mcpCall(qualifiedName: String, arguments: [String: String]) throws -> String {
            try text.mcpCall(qualifiedName: qualifiedName, arguments: arguments)
        }

        func mcpCall(qualifiedName: String, nativeArguments: [String: JSONValue]) throws -> String {
            nativeCalls += 1
            text.record(nativeArguments)
            return "native"
        }
    }

    @Test("Native strings, booleans, numbers, nulls, arrays and objects survive the MCP envelope")
    func nativeArgumentsReachTheEnvelope() throws {
        let raw = """
            {"truth":"true","flag":true,"numericText":"23","numeric":23,"none":null,
            "items":["false",false,null,3.5],"object":{"literal":"[1]","array":[1]}}
            """
        let call = TransportToolCalls.executionCall(NativeToolCall(name: name, arguments: raw))
        let runtime = RecordingRuntime()
        let endpoint: any MCPToolCalling = runtime
        #expect(try endpoint.mcpCall(qualifiedName: name, call: call) == "native")
        #expect(runtime.nativeCalls == 1)
        #expect(runtime.text.textualCalls == 0)
        let request = try #require(runtime.text.wire)
        let decoded = try JSONValue.decode(request.encoded())
        let arguments = try #require(decoded["params"]?["arguments"]?.objectValue)
        #expect(arguments == [
            "truth": .string("true"), "flag": .bool(true), "numericText": .string("23"),
            "numeric": .number(23), "none": .null,
            "items": .array([.string("false"), .bool(false), .null, .number(3.5)]),
            "object": .object(["literal": .string("[1]"), "array": .array([.number(1)])]),
        ])
        #expect(call.arguments["truth"] == "\"true\"")
        #expect(call.arguments["flag"] == "true")
        #expect(call.arguments["none"] == "null")
    }

    @Test("An emulated tool call still uses the old string-coercion path")
    func emulatedRouteKeepsLegacyCoercion() throws {
        let text = """
            ```tool
            {"name":"mcp__fixture__echo","args":{"flag":"true","items":"[1,2]","text":"hi"}}
            ```
            """
        let parsed = try #require(TransportToolCalls.resolve(native: [], content: text, finishReason: "stop").first)
        #expect(parsed.argumentSource == .emulated)
        let call = TransportToolCalls.executionCall(parsed)
        #expect(call.nativeMCPArguments == nil)
        let runtime = RecordingRuntime()
        #expect(try runtime.mcpCall(qualifiedName: name, call: call) == "legacy")
        #expect(runtime.nativeCalls == 0 && runtime.text.textualCalls == 1)
        #expect(runtime.text.wire?["params"]?["arguments"]?["flag"] == .bool(true))
        #expect(runtime.text.wire?["params"]?["arguments"]?["items"] == .array([.number(1), .number(2)]))
        #expect(runtime.text.wire?["params"]?["arguments"]?["text"] == .string("hi"))
    }

    @Test("The approval holds the executed native identity, not a type-erased sibling")
    func approvalIdentityUsesNativeDisplayAndOrigin() async {
        let string = TransportToolCalls.executionCall(NativeToolCall(name: name, arguments: #"{"value":"true"}"#))
        let bool = TransportToolCalls.executionCall(NativeToolCall(name: name, arguments: #"{"value":true}"#))
        let legacyLookalike = WebToolCall(name: name, arguments: string.arguments)
        let fingerprint = DirectTurnEngineState.fingerprint(string)
        #expect(string.arguments != bool.arguments)
        #expect(fingerprint != DirectTurnEngineState.fingerprint(bool))
        #expect(fingerprint != DirectTurnEngineState.fingerprint(legacyLookalike))

        let observed = Mutex<[String]>([])
        let gate: any TurnApprovalGate = ChatTurnApprovalGate { call, externalRead in
            let key = DirectTurnEngineState.fingerprint(call)
            observed.withLock { $0.append("\(externalRead):\(key)") }
            return .allow
        }
        #expect(await gate.approve(string) == .allow)
        #expect(await gate.approveAfterExternalRead(string, source: "fixture") == .allow)
        #expect(observed.withLock { $0 } == ["false:\(fingerprint)", "true:\(fingerprint)"])
    }

    @Test("Ordinary tools and host-owned question aliases keep their existing input shape")
    func unrelatedToolsStayTextProjected() {
        let ordinary = TransportToolCalls.executionCall(
            NativeToolCall(name: "read_file", arguments: #"{"path":"notes.txt"}"#))
        let question = TransportToolCalls.executionCall(
            NativeToolCall(name: "mcp__user__ask_user", arguments: #"{"question":"Continue?"}"#))
        #expect(ordinary.nativeMCPArguments == nil && ordinary.arguments["path"] == "notes.txt")
        #expect(question.nativeMCPArguments == nil && question.arguments["question"] == "Continue?")
    }

    @Test("An older text-only runtime does not coerce a typed tool call")
    func textOnlyRuntimeRejectsNativeArguments() {
        let call = TransportToolCalls.executionCall(NativeToolCall(name: name, arguments: #"{"value":"true"}"#))
        let runtime: any MCPToolCalling = TextRuntime()
        #expect(throws: MCPCallError.self) { try runtime.mcpCall(qualifiedName: name, call: call) }
    }

    @Test("Malformed native MCP JSON stays on the pre-approval rejection path")
    func invalidNativeArgumentIsNotAccepted() {
        #expect(IncompleteToolCallLogic.hasInvalidArguments(NativeToolCall(name: name, arguments: "[1]")))
        #expect(IncompleteToolCallLogic.hasInvalidArguments(NativeToolCall(name: name, arguments: "{\"oops\":")))
        #expect(!IncompleteToolCallLogic.hasInvalidArguments(NativeToolCall(name: name, arguments: "{}")))
    }
}
