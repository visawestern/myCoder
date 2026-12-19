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
}
