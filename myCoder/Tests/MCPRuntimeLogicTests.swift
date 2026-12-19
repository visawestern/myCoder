import Foundation
import Testing
@testable import myCoder

/// MCP-рантайм: конфиг (env/cwd), квалификация имён тулов, парсинг
/// JSON-RPC ответов, проводка в инструкцию хода и маршрутизация вызовов
/// исполнителя в реальный MCP-вызов (фейковый рантайм в тестах).
@MainActor
@Suite("MCP — рантайм тулов")
struct MCPRuntimeLogicTests {

    private final class FakeMCPRuntime: MCPToolCalling, @unchecked Sendable {
        let descriptor = MCPToolDescriptor(
            serverID: "fake",
            name: "echo",
            description: "Echo text",
            inputSchemaJSON: #"{"type":"object","properties":{"text":{"type":"string"}}}"#
        )
        var resultText = "echoed: hello"
        var failure: Error?
        private(set) var calls: [(qualifiedName: String, arguments: [String: String])] = []

        func mcpDescriptor(forQualifiedName qualifiedName: String) -> MCPToolDescriptor? {
            qualifiedName == descriptor.qualifiedName ? descriptor : nil
        }

        func mcpCall(qualifiedName: String, arguments: [String: String]) throws -> String {
            calls.append((qualifiedName, arguments))
            if let failure { throw failure }
            return resultText
        }
    }

    @Test("mcp.json: env и cwd попадают в MCPServerEntry")
    func configKeepsEnvAndCwd() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-mcp-cfg-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let url = MyCoderPaths.mcpConfigURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        {"mcpServers": {
            "srv": {"command": "/bin/true", "args": ["--x"], "cwd": "/work/dir",
                    "env": {"TOKEN": "abc", "N": "1"}}
        }}
        """.write(to: url, atomically: true, encoding: .utf8)

        let servers = AgentResourcesLoader.loadMCPServers(homeDirectory: home)
        #expect(servers.count == 1)
        let server = try #require(servers.first)
        #expect(server.cwd == "/work/dir")
        #expect(server.env == ["TOKEN": "abc", "N": "1"])
        #expect(server.command == "/bin/true")
    }

    @Test("qualifiedName: сервер и тул санитайзятся в одно стабильное имя")
    func qualifiedNaming() {
        let descriptor = MCPToolDescriptor(
            serverID: "context7", name: "resolve-library-id",
            description: "", inputSchemaJSON: "{}"
        )
        #expect(descriptor.qualifiedName == "mcp__context7__resolve_library_id")

        let dotted = MCPToolDescriptor(
            serverID: "Code Graph", name: "Explore.PATH",
            description: "", inputSchemaJSON: "{}"
        )
        #expect(dotted.qualifiedName == "mcp__code_graph__explore_path")
    }

    @Test("tools/list: дескрипторы с именами, описаниями и схемами")
    func toolsListParsing() throws {
        let json = """
        {"jsonrpc":"2.0","id":2,"result":{"tools":[
            {"name":"codegraph_explore","description":"Explore code",
             "inputSchema":{"type":"object","properties":{"query":{"type":"string"}}}},
            {"name":"codegraph_search","inputSchema":{"type":"object"}}
        ]}}
        """
        let tools = try MCPJSONRPC.tools(serverID: "codegraph", fromJSON: json)
        #expect(tools.map(\.qualifiedName) == [
            "mcp__codegraph__codegraph_explore",
            "mcp__codegraph__codegraph_search"
        ])
        #expect(tools[0].description == "Explore code")
        #expect(tools[0].inputSchemaJSON.contains("\"query\""))
        #expect(tools[1].description.isEmpty)
    }

    @Test("tools/call: текстовый контент собирается в результат")
    func callResultParsing() throws {
        let json = """
        {"jsonrpc":"2.0","id":3,"result":{"content":[
            {"type":"text","text":"hello "},{"type":"text","text":"world"}
        ],"isError":false}}
        """
        #expect(try MCPJSONRPC.callText(fromJSON: json) == "hello world")
    }

    @Test("tools/call: isError и JSON-RPC error дают текст ошибки сервера")
    func callErrorParsing() {
        let isErrorJSON = """
        {"jsonrpc":"2.0","id":3,"result":{"content":[
            {"type":"text","text":"tool exploded"}
        ],"isError":true}}
        """
        #expect(throws: MCPCallError.serverMessage("tool exploded")) {
            _ = try MCPJSONRPC.callText(fromJSON: isErrorJSON)
        }

        let rpcErrorJSON = """
        {"jsonrpc":"2.0","id":3,"error":{"code":-32602,"message":"Invalid params"}}
        """
        #expect(throws: MCPCallError.serverMessage("Invalid params")) {
            _ = try MCPJSONRPC.callText(fromJSON: rpcErrorJSON)
        }
    }

    @Test("Аргументы: строки протокола превращаются в типизированные значения")
    func typedArguments() {
        let object = MCPArguments.typedObject(from: [
            "limit": "5",
            "ratio": "1.5",
            "flag": "true",
            "name": "plain",
            "payload": #"{"a":1}"#,
            "list": "[1,2]"
        ])
        #expect(object["limit"] == 5)
        #expect(object["ratio"] == 1.5)
        #expect(object["flag"] == true)
        #expect(object["name"] == "plain")
        #expect(object["payload"] == ["a": 1])
        #expect(object["list"] == [1, 2])
        // Целое больше 2^53 числом потеряло бы точность — остаётся строкой.
        #expect(MCPArguments.typedValue("123456789012345678") == "123456789012345678")
    }

    @Test("Гейт: MCP-вызов ниже fullAccess требует одобрения, на fullAccess — разрешён")
    func accessGateForMCP() {
        let call = WebToolCall(name: "mcp__context7__resolve_library_id", arguments: [:])
        #expect(WebToolAccessGate.permission(
            for: call, accessLevel: .askBeforeChanges) == .requireApproval)
        #expect(WebToolAccessGate.permission(
            for: call, accessLevel: .fullAccess) == .allow)
    }

    @Test("Инструкция хода с MCP-тулами: квалифицированные имена и схемы в гайде")
    func guideIncludesMCPTools() {
        let descriptor = MCPToolDescriptor(
            serverID: "codegraph", name: "codegraph_explore",
            description: "Explore code",
            inputSchemaJSON: #"{"type":"object","properties":{"query":{"type":"string"}}}"#
        )
        let withMCP = ToolInstructionGuide.build(
            tools: [], agentMode: .build, mcpTools: [descriptor])
        #expect(withMCP.contains("### mcp__codegraph__codegraph_explore"))
        #expect(withMCP.contains("\"query\""))

        let without = ToolInstructionGuide.build(tools: [], agentMode: .build)
        #expect(!without.contains("mcp__"))

        let instruction = TurnDelivery.systemInstruction(
            route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"),
            userRules: "", projectRoot: "/project", isProject: true,
            agentMode: .build, archive: .disabled,
            mcpTools: [descriptor]
        )
        #expect(instruction.contains("mcp__codegraph__codegraph_explore"))
    }

    @Test("Исполнитель маршрутизирует MCP-вызов в рантайм и возвращает результат")
    func executorRoutesToMCP() async throws {
        let fake = FakeMCPRuntime()
        var executor = ProjectWebToolExecutor(
            projectRoot: "/tmp/mycoder-mcp-test",
            accessLevel: .fullAccess
        )
        executor.mcpRuntime = fake

        let result = await executor.execute(
            WebToolCall(name: "mcp__fake__echo", arguments: ["text": "hello"]),
            userApproved: true
        )
        // Вывод MCP помечен недоверенным (книга 8.2).
        #expect(result.contains("echoed: hello"))
        #expect(result.contains("<untrusted"))
        #expect(fake.calls.first?.qualifiedName == "mcp__fake__echo")
        #expect(fake.calls.first?.arguments["text"] == "hello")
    }

    @Test("Исполнитель честно возвращает ошибку MCP-сервера модели")
    func executorReportsMCPError() async throws {
        let fake = FakeMCPRuntime()
        fake.failure = MCPCallError.serverMessage("server down")
        var executor = ProjectWebToolExecutor(
            projectRoot: "/tmp/mycoder-mcp-test",
            accessLevel: .fullAccess
        )
        executor.mcpRuntime = fake

        let result = await executor.execute(
            WebToolCall(name: "mcp__fake__echo", arguments: [:]),
            userApproved: true
        )
        #expect(result.contains("server down"))
        #expect(result.contains("mcp__fake__echo"))
    }
}
