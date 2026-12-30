import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("MCP · один каталог на живое соединение", .timeLimit(.minutes(1)))
struct MCPDiscoveryReuseTests {
    private func server(_ file: URL, name: String = "echo") -> MCPServerEntry {
        let script = StdioMCPSessionConcurrencyTests.fakeServer
            .replacingOccurrences(of: "\"name\":\"echo\"", with: "\"name\":\"\(name)\"")
        return MCPServerEntry(id: "demo", name: "demo", command: "/bin/sh", isEnabled: true,
                              args: ["-c", script], env: ["MCP_TEST_LOG": file.path])
    }

    private func methods(_ file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { line in
            let message = try JSONValue.decode(Data(line.utf8))
            return try #require(message["method"]?.stringValue)
        }
    }

    @Test("Четыре одновременных запроса, повтор, перенастройка и отключение")
    func coalescedDiscovery() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let runtime = LiveMCPRuntime()
        let entry = server(file)
        await withTaskGroup(of: [String].self) { group in
            for _ in 0..<4 {
                group.addTask { await runtime.discover(servers: [entry, entry]).tools.map(\.name) }
            }
            for await tools in group { #expect(tools == ["echo"]) }
        }
        _ = await runtime.discover(servers: [entry])
        let first = try methods(file)
        #expect(first == ["initialize", "notifications/initialized", "tools/list"])
        let replaced = await runtime.discover(servers: [server(file, name: "other")])
        #expect(replaced.tools.map(\.name) == ["other"])
        #expect(runtime.mcpDescriptor(forQualifiedName: "mcp__demo__echo") == nil)
        let empty = await runtime.discover(servers: [])
        #expect(empty.tools.isEmpty)
        #expect(runtime.mcpDescriptor(forQualifiedName: "mcp__demo__other") == nil)
    }

    @Test("Повторное чтение схем не повторяет initialize")
    func refresh() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let runtime = LiveMCPRuntime(cacheLifetime: .zero)
        for _ in 0..<2 { _ = await runtime.discover(servers: [server(file)]) }
        _ = await runtime.discover(servers: [])
        let requests = try methods(file)
        #expect(requests == ["initialize", "notifications/initialized", "tools/list", "tools/list"])
    }

    @Test("Ошибка initialize не публикует инструменты и текст ответа сервера")
    func rejectedInitialization() async {
        let script = StdioMCPSessionConcurrencyTests.fakeServer.replacingOccurrences(
            of: #""result":{}"#, with: #""error":{"code":401,"message":"private detail"}"#
        )
        let entry = MCPServerEntry(id: "demo", name: "demo", command: "/bin/sh", isEnabled: true,
                                   args: ["-c", script])
        let runtime = LiveMCPRuntime()
        let result = await runtime.discover(servers: [entry])
        #expect(result.tools.isEmpty)
        #expect(result.failures["demo"] == "discovery failed")
        #expect(runtime.mcpDescriptor(forQualifiedName: "mcp__demo__echo") == nil)
    }

    @Test("Молчащий сервер не блокирует доступ к каталогу работающего сервера")
    func discoveryDeadline() async {
        let slow = MCPServerEntry(id: "slow", name: "slow", command: "/bin/sh", isEnabled: true,
                                  args: ["-c", "while read -r line; do :; done"])
        let fast = MCPServerEntry(id: "demo", name: "demo", command: "/bin/sh", isEnabled: true,
                                  args: ["-c", StdioMCPSessionConcurrencyTests.fakeServer])
        let runtime = LiveMCPRuntime()
        runtime.discoveryTimeout = 2
        let result = await runtime.discover(servers: [slow, fast])
        #expect(result.tools.map(\.name) == ["echo"])
        #expect(result.failures == ["slow": "timeout"])
        _ = await runtime.discover(servers: [])
    }

    @Test("Captured discovery pins the same tool to one actual connection; a replacement cannot borrow it")
    func capturedDiscoveryRejectsSameSchemaReplacement() async throws {
        let firstLog = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let secondLog = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: firstLog) // best-effort: fixture-owned log
            try? FileManager.default.removeItem(at: secondLog) // best-effort: fixture-owned log
        }
        let runtime = LiveMCPRuntime()
        let first = await runtime.discoverBound(servers: [server(firstLog)])
        let bound = try #require(first.bindings.first)
        #expect(first.tools == [bound.descriptor])
        let name = bound.descriptor.qualifiedName
        #expect(runtime.capturedMCPBinding(forExactName: name) == bound)
        #expect(runtime.capturedMCPBinding(forExactName: name + " ") == nil)
        let call = WebToolCall(name: name, arguments: [:])
        #expect(try runtime.callCapturedMCP(bound, call: call).hasPrefix("call-"))
        let second = await runtime.discoverBound(servers: [server(secondLog)])
        let replacement = try #require(second.bindings.first)
        #expect(replacement.descriptor == bound.descriptor)
        #expect(replacement.connection.incarnation != bound.connection.incarnation)
        #expect(throws: LiveMCPRuntime.CapturedCallRefusal.staleBinding) {
            try runtime.callCapturedMCP(bound, call: call)
        }
        #expect(try methods(firstLog).filter { $0 == "tools/call" }.count == 1)
        #expect(try methods(secondLog).filter { $0 == "tools/call" }.isEmpty)
        #expect(try runtime.callCapturedMCP(replacement, call: call).hasPrefix("call-"))
        _ = await runtime.discoverBound(servers: [])
        #expect(runtime.capturedMCPBinding(forExactName: name) == nil)
        #expect(throws: LiveMCPRuntime.CapturedCallRefusal.staleBinding) {
            try runtime.callCapturedMCP(replacement, call: call)
        }
        #expect(try methods(secondLog).filter { $0 == "tools/call" }.count == 1)
    }

    @Test("Canonically equivalent but byte-distinct environment configuration replaces the actual same-schema session")
    func byteDistinctConfigCannotReuseCapturedSession() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) } // best-effort: fixture-owned log
        let runtime = LiveMCPRuntime()
        let entry = server(file)
        let oldMarker = "e\u{301}"
        let newMarker = "é"
        let oldConfig = MCPServerEntry(id: entry.id, name: entry.name, command: entry.command,
            isEnabled: true, args: entry.args, env: entry.env.merging(["MCP_SYNTHETIC_MARKER": oldMarker]) { _, value in value })
        let newConfig = MCPServerEntry(id: entry.id, name: entry.name, command: entry.command,
            isEnabled: true, args: entry.args, env: entry.env.merging(["MCP_SYNTHETIC_MARKER": newMarker]) { _, value in value })
        #expect(oldConfig == newConfig)
        #expect(!oldMarker.utf8.elementsEqual(newMarker.utf8))
        let initial = await runtime.discoverBound(servers: [oldConfig])
        let captured = try #require(initial.bindings.first)
        let replaced = await runtime.discoverBound(servers: [newConfig])
        let replacement = try #require(replaced.bindings.first)
        #expect(initial.tools == replaced.tools)
        #expect(captured.connection.incarnation != replacement.connection.incarnation)
        let call = WebToolCall(name: captured.descriptor.qualifiedName, arguments: [:])
        #expect(throws: LiveMCPRuntime.CapturedCallRefusal.staleBinding) {
            try runtime.callCapturedMCP(captured, call: call)
        }
        #expect(try methods(file).filter { $0 == "tools/call" }.isEmpty)
        #expect(try runtime.callCapturedMCP(replacement, call: call).hasPrefix("call-"))
        _ = await runtime.discoverBound(servers: [])
        let requests = try methods(file)
        #expect(requests.filter { $0 == "initialize" }.count == 2)
        #expect(requests.filter { $0 == "tools/list" }.count == 2)
        #expect(requests.filter { $0 == "tools/call" }.count == 1)
    }

    @Test("An unchanged same-session refresh preserves the exact captured catalog witness")
    func capturedRefreshKeepsWitness() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) } // best-effort: fixture-owned log
        let runtime = LiveMCPRuntime(cacheLifetime: .zero)
        let entry = server(file)
        let initial = await runtime.discoverBound(servers: [entry])
        let refreshed = await runtime.discoverBound(servers: [entry])
        #expect(initial.bindings.count == 1)
        #expect(initial.bindings == refreshed.bindings)
        _ = await runtime.discoverBound(servers: [])
        #expect(try methods(file) == ["initialize", "notifications/initialized", "tools/list", "tools/list"])
    }

    @Test("40 инструментов занимают одну строку MCP в консоли и 40 схем в запросе")
    func catalogSummary() throws {
        var tools: [MCPToolDescriptor] = []
        for (id, count) in [("appdisign", 25), ("blender", 13), ("context7", 2)] {
            for n in 0..<count {
                tools.append(.init(serverID: id, name: "long_example_tool_\(n)", description: "demo",
                                   inputSchemaJSON: #"{"type":"object","properties":{}}"#))
            }
        }
        let turn = TurnDelivery.build(
            route: .openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "mock"),
            userRules: "", projectRoot: ".", isProject: false, agentMode: .build,
            forceAllTools: true, message: "Review", archive: .disabled, mcpTools: tools)
        let lines = turn.contract.consoleLines
        #expect(lines.filter { $0.contains("MCP") }.count == 1)
        #expect(lines.contains { $0.contains("appdisign × 25, blender × 13, context7 × 2") })
        #expect(!lines.contains { $0.contains("mcp__") })
        let wire = try #require(turn.contract.nativeTools(supported: true))
        #expect(wire.map(\.name) == turn.contract.names)
        #expect(wire.filter { $0.name.hasPrefix("mcp__") }.count == 40)
    }
}
