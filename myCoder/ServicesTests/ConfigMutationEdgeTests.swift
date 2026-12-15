import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Edge/failing-ветви чистых JSON-мутаций конфигов MCP/LSP и health-логики.
@Suite("Config mutation — edge-ветви")
struct ConfigMutationEdgeTests {

    @Test("MCPConfigMutationLogic: невалидный JSON → throw")
    func mcpInvalidJSON() {
        let bad = Data("not json".utf8)
        #expect(throws: (any Error).self) { try MCPConfigMutationLogic.setDisabled(data: bad, id: "x", disabled: true) }
        #expect(throws: (any Error).self) { try MCPConfigMutationLogic.remove(data: bad, id: "x") }
    }

    @Test("MCPConfigMutationLogic: setDisabled/remove валидный документ")
    func mcpValid() throws {
        let data = Data(#"{"mcpServers":{"a":{"command":"x"}}}"#.utf8)
        let disabled = try MCPConfigMutationLogic.setDisabled(data: data, id: "a", disabled: true)
        #expect(!disabled.isEmpty)
        let removed = try MCPConfigMutationLogic.remove(data: data, id: "a")
        #expect(!removed.isEmpty)
    }

    @Test("LSPConfigMutationLogic: невалидный JSON → throw")
    func lspInvalidJSON() {
        let bad = Data("garbage".utf8)
        #expect(throws: (any Error).self) { try LSPConfigMutationLogic.setDisabled(data: bad, id: "x", disabled: true) }
        #expect(throws: (any Error).self) { try LSPConfigMutationLogic.remove(data: bad, id: "x") }
    }

    @Test("LSPConfigMutationLogic: upsert/setDisabled/remove")
    func lspMutations() throws {
        let empty = Data(#"{"servers":{}}"#.utf8)
        let upserted = try LSPConfigMutationLogic.upsertServer(data: empty, id: "s", command: "cmd", args: ["a"], languages: ["swift"])
        #expect(!upserted.isEmpty)
        let disabled = try LSPConfigMutationLogic.setDisabled(data: upserted, id: "s", disabled: true)
        #expect(!disabled.isEmpty)
        let removed = try LSPConfigMutationLogic.remove(data: upserted, id: "s")
        #expect(!removed.isEmpty)
    }

    @Test("MCPHealthCheckLogic.status: все комбинации")
    func healthStatus() {
        let now = Date()
        #expect(MCPHealthCheckLogic.status(isEnabled: false, lastCheck: now, lastStatus: true) == .unknown)
        #expect(MCPHealthCheckLogic.status(isEnabled: true, lastCheck: nil, lastStatus: nil) == .unknown)
        #expect(MCPHealthCheckLogic.status(isEnabled: true, lastCheck: now.addingTimeInterval(-99999), lastStatus: true) == .unknown)
        #expect(MCPHealthCheckLogic.status(isEnabled: true, lastCheck: now, lastStatus: true) == .healthy)
        #expect(MCPHealthCheckLogic.status(isEnabled: true, lastCheck: now, lastStatus: false) == .unhealthy)
    }
}
