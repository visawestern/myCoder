import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("An activated instruction retains the actual discovery witness", .timeLimit(.minutes(1)))
struct TurnCapturedMCPAdapterTests {
    private let route = SendRoute.openAICompatible(baseURL: "http://127.0.0.1", apiKey: nil, model: "fixture")

    private func instruction(home: URL, tools: [MCPToolDescriptor],
                             bindings: [CapturedTurnToolAdmission.MCPBinding]?) -> TurnDelivery.Instruction {
        TurnDelivery.build(route: route, userRules: "", projectRoot: "", isProject: false,
            agentMode: .build, contextLimitTokens: 128_000, forceAllTools: true,
            homeDirectory: home, message: "Fixture", archive: .disabled, mcpTools: tools,
            contextMode: .normal, capturedMCPBindings: bindings)
    }

    @Test("Same-discovery bindings survive instruction construction and never refresh through a name")
    func actualDiscoveryIsRetained() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(
            "mycoder-captured-instruction-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) } // best-effort: fixture-owned directory
        let runtime = LiveMCPRuntime()
        let script = StdioMCPSessionConcurrencyTests.fakeServer
        let first = MCPServerEntry(id: "fixture", name: "fixture", command: "/bin/sh", isEnabled: true,
            args: ["-c", script], env: ["MC_TEST_MARKER": "first"])
        let second = MCPServerEntry(id: "fixture", name: "fixture", command: "/bin/sh", isEnabled: true,
            args: ["-c", script], env: ["MC_TEST_MARKER": "second"])
        let before = await runtime.discoverBound(servers: [first])
        let old = try #require(before.bindings.first)
        let name = old.descriptor.qualifiedName
        let unbound = MCPToolDescriptor(serverID: "fixture", name: "unbound", description: "not verified",
                                        inputSchemaJSON: #"{"type":"object"}"#)
        let tools = before.tools + [unbound]
        let preview = instruction(home: home, tools: tools, bindings: nil)
        #expect(preview.contract.capturedAdmission == nil)
        #expect(preview.contract.mcp.count == 2)

        let actual = instruction(home: home, tools: tools, bindings: before.bindings)
        #expect(actual.contract.mcp == [old.descriptor])
        #expect(!actual.text.contains(unbound.qualifiedName))
        #expect(actual.contract.nativeTools(supported: true)?.map(\.name) == actual.contract.names)
        let boundary = try #require(actual.contract.capturedAdmission)
        let proposed = WebToolCall(name: name, arguments: [:])
        #expect(boundary.decision(for: proposed, liveMCP: .bound(old)) == .matchedMCP(old))
        #expect(boundary.decision(for: .init(name: unbound.qualifiedName, arguments: [:]),
                                  liveMCP: .absent) == .refused(.notAdvertised))
        #expect(try runtime.callCapturedMCP(old, call: proposed).hasPrefix("call-"))

        let after = await runtime.discoverBound(servers: [second])
        let replacement = try #require(after.bindings.first)
        #expect(replacement.descriptor == old.descriptor)
        #expect(replacement.connection != old.connection)
        #expect(boundary.decision(for: proposed, liveMCP: .bound(replacement)) == .refused(.staleMCPBinding))
        #expect(throws: LiveMCPRuntime.CapturedCallRefusal.staleBinding) {
            try runtime.callCapturedMCP(old, call: proposed)
        }
        _ = await runtime.discoverBound(servers: [])
    }

    @Test("Activation filters a descriptor-only, ambiguous or altered witness before publishing schemas")
    func rejectsUnverifiedAdvertisements() throws {
        let descriptor = MCPToolDescriptor(serverID: "fixture", name: "echo",
                                          description: "example", inputSchemaJSON: #"{"type":"object"}"#)
        let witness = CapturedTurnToolAdmission.MCPBinding(descriptor: descriptor,
            connection: .init(incarnation: UUID(), catalogRevision: UUID()))
        let changed = MCPToolDescriptor(serverID: descriptor.serverID, name: descriptor.name,
            description: "changed", inputSchemaJSON: descriptor.inputSchemaJSON)
        #expect(CapturedTurnToolAdmission.verifiedMCPDescriptors([descriptor], bindings: []) == [])
        #expect(CapturedTurnToolAdmission.verifiedMCPDescriptors([descriptor], bindings: [witness, witness]) == [])
        #expect(CapturedTurnToolAdmission.verifiedMCPDescriptors([changed], bindings: [witness]) == [])
        #expect(CapturedTurnToolAdmission.verifiedMCPDescriptors([descriptor, descriptor], bindings: [witness]) == [])
        #expect(CapturedTurnToolAdmission.verifiedMCPDescriptors([descriptor], bindings: [witness]) == [descriptor])
    }
}
