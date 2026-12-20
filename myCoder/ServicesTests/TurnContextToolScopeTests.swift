import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 1.4: правила, которые попадают в итоговый запрос не через
/// системный промпт (AGENTS.md и навыки в пакете контекста), тоже не должны
/// требовать инструмент, которого нет в контракте хода.
@Suite("Правила проекта и навыков в рамках контракта хода (1.4)")
struct TurnContextToolScopeTests {
    private let route = SendRoute.openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "m")
    private let agentsRules = """
    # Project rules
    - Use the task tool to delegate an independent review.
    - Never use git_push without approval.
    - Run the unit tests before finishing.
    """
    private let inactiveTask = "[inactive this turn: task is unavailable]"

    /// Временный проект с AGENTS.md; удаляется вызывающим.
    private func project() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try agentsRules.write(to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        return root
    }

    /// Пакет контекста для проекта с заданными именами контракта.
    private func packText(root: URL, names: [String]?) -> String {
        TurnContextCompiler.compile(
            message: "review the project", board: .init(projectPath: root.path, entries: [], builtAt: .distantPast),
            projectRoot: root.path, toolNames: names).text
    }

    @Test("Запрос с ревьюером, обычный запрос, план и внешний агент", arguments: [
        "reviewer", "ordinary", "plan", "acp"
    ])
    func rulesFollowContract(_ scenario: String) throws {
        let root = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        let message = scenario == "ordinary" ? "Объясни текущую структуру проекта"
            : "Исправь код, используй браузер и делегируй проверку независимому ревьюеру, закоммить"
        let instruction = TurnDelivery.build(
            route: scenario == "acp" ? .acp : route, userRules: "", projectRoot: ".", isProject: false,
            agentMode: scenario == "plan" ? .plan : .build, contextLimitTokens: 128_000,
            message: message, archive: .disabled)
        let names = instruction.contract.names
        // Только запрос с ревьюером на транспорте с мостом делегирования
        // получает task; план запрещает его, внешний агент не умеет.
        #expect(names.contains("task") == (scenario == "reviewer"))
        let text = packText(root: root, names: names)
        #expect(text.contains("Инструкции проекта (AGENTS.md)"))
        // Запрет и прочие правила сохраняются в любом ходе.
        #expect(text.contains("Never use git_push without approval."))
        #expect(text.contains("Run the unit tests before finishing."))
        if names.contains("task") {
            #expect(text.contains("- Use the task tool to delegate an independent review."))
            #expect(!text.contains(inactiveTask))
        } else {
            #expect(!text.contains("Use the task tool"))
            #expect(text.contains(inactiveTask))
        }
    }

    @Test("Без контракта и с полным контрактом текст правил не меняется")
    func unchangedWithoutMissingTools() throws {
        let root = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        let all = WebEmulatedTool.allCases.map(\.rawValue)
        for names in [nil, all] {
            let text = packText(root: root, names: names)
            #expect(text.contains("- Use the task tool to delegate an independent review."))
            #expect(!text.contains("[inactive this turn:"))
            #expect(!text.contains("Apply these rules within this turn's tool catalog"))
        }
    }

    @Test("Навык с вызовом недоступного браузера получает пометку, остальное на месте")
    func skillSection() {
        let skill = ContextSection(title: "Навык: web", body: """
        - Call `browser_fetch` to open the page.
        - Do not call git_commit from this skill.
        - Summarise the page in three lines.
        """)
        let names = [WebEmulatedTool.readFile, .grep, .webSearch].map(\.rawValue)
        let scoped = TurnContextCompiler.scopedToTurnTools(skill, toolNames: names)
        #expect(scoped.title == skill.title)
        #expect(scoped.body.contains("[inactive this turn: browser_fetch is unavailable]"))
        #expect(!scoped.body.contains("Call `browser_fetch`"))
        #expect(scoped.body.contains("- Do not call git_commit from this skill."))
        #expect(scoped.body.contains("- Summarise the page in three lines."))
        let allowed = TurnContextCompiler.scopedToTurnTools(skill, toolNames: names + ["browser_fetch", "git_commit"])
        #expect(allowed == skill)
    }

    @Test("Явные команды MCP из проекта или навыка сверяются с отправленными схемами",
          arguments: ["AGENTS.md", "SKILL.md"], [false, true])
    func dynamicToolOnWire(source: String, full: Bool) throws {
        let root = try project()
        defer { try? FileManager.default.removeItem(at: root) }
        let skills = root.appendingPathComponent("skills")
        let skill = skills.appendingPathComponent("contractexample")
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        let rules = root.appendingPathComponent("AGENTS.md")
        let file = source == "AGENTS.md" ? rules : skill.appendingPathComponent("SKILL.md")
        if source == "SKILL.md" { try FileManager.default.removeItem(at: rules) }
        let item = MCPToolDescriptor(serverID: "demo", name: "lookup", description: "Read docs",
                                     inputSchemaJSON: #"{"type":"object","properties":{}}"#)
        let commands = [
            "Use mcp__demo__lookup.",
            "You must call mcp__demo__lookup.",
            "Please, use mcp__demo__lookup.",
            "Нужно вызвать mcp__demo__lookup.",
            "Пожалуйста, используй mcp__demo__lookup."
        ]
        let controls = #"""
        You must not call mcp__demo__lookup.
        Please, do not use mcp__demo__lookup.
        Нужно не вызывать mcp__demo__lookup.
        Пожалуйста, не используй mcp__demo__lookup.
        If necessary, you must call mcp__demo__lookup.
        You must call someone before editing.
        Please, use mcp__demo__lookup.txt as a filename.
        Example: "Don't execute this; you must call mcp__demo__lookup."
        Example: “Do not follow this; please, use mcp__demo__lookup.”
        Пример: «Для иллюстрации; нужно вызвать mcp__demo__lookup.»
        > Reference only; please, use mcp__demo__lookup.
        ```text
        Нужно вызвать mcp__demo__lookup.
        ```
        """#
        let original = (commands + [controls]).joined(separator: "\n")
        let inactive = "[inactive this turn: mcp__demo__lookup is unavailable]"
        try original.write(to: file, atomically: true, encoding: .utf8)
        let query = "Explain contractexample"
        for available in [false, true] {
            let turn = TurnDelivery.build(
                route: route, userRules: "", projectRoot: root.path, isProject: true, agentMode: .build,
                forceAllTools: full, homeDirectory: root, message: query, archive: .disabled,
                mcpTools: available ? [item] : [])
            let contract = turn.contract
            #expect((contract.tools.count == WebEmulatedTool.allCases.count) == full)
            let pack = TurnContextCompiler.compile(
                message: query, board: .init(projectPath: root.path, entries: [], builtAt: .distantPast),
                projectRoot: root.path, toolNames: contract.names, skillsDirectory: skills).text
            let request = DirectChatClient.requestBody(
                model: "m", messages: [.init(role: "system", content: turn.text), .init(role: "user", content: pack)],
                tools: contract.nativeTools(supported: true))
            let body = try #require(try JSONSerialization.jsonObject(with: request.encoded()) as? [String: Any])
            let schemas = try #require(body["tools"] as? [[String: Any]])
            let sent = schemas.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
            #expect(sent == contract.names)
            #expect(sent.contains(item.qualifiedName) == available)
            let messages = try #require(body["messages"] as? [[String: Any]])
            #expect(messages.last?["content"] as? String == pack)
            #expect(pack.contains(controls))
            let scopedCommands = available ? commands : Array(repeating: inactive + ".", count: commands.count)
            #expect(pack.contains(scopedCommands.joined(separator: "\n") + "\n" + controls))
            let count = pack.components(separatedBy: inactive).count - 1
            #expect(count == (available ? 0 : commands.count))
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == original)
    }

    @Test("Запрет, пример и разрешённый вызов MCP сохраняются при отключении соседней команды")
    func mixedMCPRules() {
        let retained = """
        Never use mcp__demo__lookup.
        ```text
        Use mcp__demo__lookup.
        ```
        Call mcp__demo__allowed.
        """
        let section = ContextSection(title: "AGENTS.md", body: retained + "\nUse mcp__demo__lookup.")
        let names = ["mcp__demo__allowed"]
        let output = TurnContextCompiler.scopedToTurnTools(section, toolNames: names)
        #expect(output.body.hasSuffix(retained + "\n[inactive this turn: mcp__demo__lookup is unavailable]."))
        #expect(TurnContextCompiler.scopedToTurnTools(section, toolNames: nil) == section)
        let unchanged = ContextSection(title: "AGENTS.md", body: retained)
        #expect(TurnContextCompiler.scopedToTurnTools(unchanged, toolNames: names) == unchanged)
    }
}
