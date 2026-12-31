import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Turn delivery across transports")
struct TurnDeliveryTests {
    @Test func nativeRuntimeIsNotGivenAnUnconnectedEmulatedToolProtocol() {
        let native = TurnDelivery.systemInstruction(route: .mimoServe, userRules: "RULES", projectRoot: "/project", isProject: true, agentMode: .build)
        #expect(native.contains("RULES"))
        #expect(native.contains("native tools"))
        #expect(!native.contains("```tool"))
        let direct = TurnDelivery.systemInstruction(route: .openAICompatible(baseURL: "http://local", apiKey: nil, model: "model"), userRules: "RULES", projectRoot: "/project", isProject: true, agentMode: .build)
        #expect(direct.contains("```tool"))
        #expect(direct.contains("read_file"))
    }
    @Test func profileAndModeProduceOneHonestToolCatalog() {
        let minimal = ToolInstructionGuide.build(tools: HarnessProfile.minimal.tools, agentMode: .build)
        #expect(minimal.contains("### read_file"))
        #expect(!minimal.contains("### browser_fetch"))
        // Инструменты вне контракта названы честно — без обещания прислать схему.
        #expect(minimal.contains("Not in this turn's contract"))
        #expect(!minimal.contains("available on request"))

        let plan = ToolInstructionGuide.build(tools: HarnessProfile.full.tools, agentMode: .plan)
        #expect(plan.contains("### task_create"))
        // Авто-перенаправление (owner 2026-12-08): write_file в plan-контракте
        // есть — хост уводит запись в память чата, а не на диск.
        #expect(plan.contains("### write_file"))
        #expect(plan.contains("Mode: Plan"))

        let compose = ToolInstructionGuide.build(tools: HarnessProfile.full.tools, agentMode: .compose)
        #expect(!compose.contains("### write_file"))
        #expect(compose.contains("Mode: Compose"))
        #expect(!compose.contains("### task_create"))
        #expect(compose.contains("### run_command"))
        #expect(compose.contains("Read-only recognition is host policy"))
    }

    @Test func catalogRevisionTracksModeToolsSkillsAndMCP() {
        let first = ToolCatalogSnapshot(
            tools: HarnessProfile.minimal.tools,
            agentMode: .build,
            skillIDs: ["tdd-workflow"],
            mcpServerIDs: []
        )
        #expect(first.revision == ToolCatalogSnapshot(
            tools: HarnessProfile.minimal.tools.reversed(),
            agentMode: .build,
            skillIDs: ["tdd-workflow"],
            mcpServerIDs: []
        ).revision)
        #expect(first.revision != ToolCatalogSnapshot(
            tools: HarnessProfile.standard.tools,
            agentMode: .build,
            skillIDs: ["tdd-workflow"],
            mcpServerIDs: []
        ).revision)
        #expect(first.text.contains("tdd-workflow"))
        #expect(!first.text.contains("Installed MCP servers:"))
        #expect(first.text.contains("Catalog revision: \(first.revision)"))
    }

    @Test func systemInstructionRebuildsMCPWithoutDiscoveringUnselectedSkills() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-prompt-catalog-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let mcpURL = MyCoderPaths.mcpConfigURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: mcpURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"{"mcpServers":{"docs":{"command":"docs-server"}}}"#.write(
            to: mcpURL, atomically: true, encoding: .utf8
        )
        let route = SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model")
        let beforeSkill = TurnDelivery.systemInstruction(
            route: route, userRules: "", projectRoot: "/project", isProject: true,
            agentMode: .build, profile: .minimal, homeDirectory: home
        )
        let revision = try #require(beforeSkill.split(separator: "\n").first { $0.hasPrefix("Catalog revision:") })
        #expect(AgentResourcesLoader.loadSkills(homeDirectory: home).isEmpty)

        // Installed filesystem guidance is not an admitted task-specific card.
        // Its mere presence must neither inject its text nor change the active catalog.
        let skillID = "tdd-workflow"
        let skillBody = "UNSELECTED_TDD_FIXTURE"
        let skillDir = MyCoderPaths.skillsDir(homeDirectory: home).appendingPathComponent(skillID)
        try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
        try skillBody.write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        #expect(AgentResourcesLoader.loadSkills(homeDirectory: home).map(\.id) == [skillID])
        let minimal = TurnDelivery.systemInstruction(
            route: route, userRules: "", projectRoot: "/project", isProject: true,
            agentMode: .build, profile: .minimal, homeDirectory: home
        )
        let afterSkill = try #require(minimal.split(separator: "\n").first { $0.hasPrefix("Catalog revision:") })
        #expect(afterSkill == revision)
        #expect(!minimal.contains(skillID))
        #expect(!minimal.contains(skillBody))
        #expect(!minimal.contains("Installed skills:"))
        #expect(minimal.contains("Installed MCP servers: docs"))
        #expect(minimal.contains("These are configured resources, not emulated tool declarations"))
        #expect(minimal.contains("use only schemas actually supplied by the runtime"))
        #expect(!minimal.contains("### docs"))
        #expect(!minimal.contains("### browser_fetch"))

        let plan = TurnDelivery.systemInstruction(
            route: route, userRules: "", projectRoot: "/project", isProject: true,
            agentMode: .plan, profile: .minimal, homeDirectory: home
        )
        #expect(plan.contains("You are in Plan mode"))
        #expect(plan.contains("### write_file"))
        #expect(plan.contains("stored nowhere"))
        #expect(!plan.contains(skillID))
        #expect(!plan.contains(skillBody))
        #expect(plan != minimal)

        // Реальное изменение ресурсов читается заново, а не из кэша прошлого хода.
        try FileManager.default.removeItem(at: mcpURL)
        let withoutMCP = TurnDelivery.systemInstruction(
            route: route, userRules: "", projectRoot: "/project", isProject: true,
            agentMode: .build, profile: .minimal, homeDirectory: home
        )
        let afterMCP = try #require(withoutMCP.split(separator: "\n").first { $0.hasPrefix("Catalog revision:") })
        #expect(afterMCP != afterSkill)
        #expect(!withoutMCP.contains("Installed MCP servers: docs"))
        #expect(!withoutMCP.contains(skillID))
        #expect(withoutMCP != minimal)
    }

    @Test func embeddedTransportReceivesSystemEveryTurn() {
        let wire = TurnDelivery.embedded(system: "SYSTEM", context: "EVIDENCE", request: "REQUEST")
        #expect(wire == "## Системная инструкция\nSYSTEM\n\n## Точечный контекст\nEVIDENCE\n\n## Запрос пользователя\nREQUEST")
        #expect(TurnDelivery.embedded(system: "SYSTEM", context: "", request: "SECOND").contains("SYSTEM"))
    }
    @Test func emptyIndexStillPreservesHistoryAndRules() {
        let result = SendContextPreparationLogic.prepare(message: "what next", records: [], projectPath: "/nonexistent", isEnabled: true, priorTurns: [.init(role: "user", content: "keep backwards compatibility", isFinished: true)], systemPrompt: "RULES")
        #expect(result.pack?.text.contains("keep backwards compatibility") == true)
        #expect(result.pack?.auditText.contains("RULES") == true)
    }
    @Test func noMatchingCodeRetainsPlannerGaps() {
        let result = SendContextPreparationLogic.prepare(message: "request", records: [], projectPath: "/nonexistent", isEnabled: true, localPlan: .init(plan: nil, status: .fallback(reason: "no internal model assigned"), dropped: []), systemPrompt: "RULES")
        #expect(result.pack?.text.contains("no internal model assigned") == true)
        #expect(result.pack?.unknowns.isEmpty == false)
    }
    @Test func goalTurnAlwaysLearnsWriteTools() {
        let route = SendRoute.openAICompatible(baseURL: "http://local", apiKey: nil, model: "model")
        let research = TurnDelivery.systemInstruction(
            route: route, userRules: "", projectRoot: "/tmp/project",
            isProject: true, agentMode: .build,
            message: "исследуй рынок конкурентов и сравни подходы",
            isGoalTurn: false, archive: .disabled)
        #expect(!research.contains("write via write_file/edit_file"))
        #expect(!research.contains("### write_file"))

        let goal = TurnDelivery.systemInstruction(
            route: route, userRules: "", projectRoot: "/tmp/project",
            isProject: true, agentMode: .build,
            message: "исследуй рынок конкурентов и сравни подходы",
            isGoalTurn: true, archive: .disabled)
        #expect(goal.contains("write via write_file/edit_file"))
        #expect(goal.contains("### write_file"))
    }
    @Test func codeFencesDoNotCreateFalseInspectionTabs() {
        let text = "## Файлы\n```md\n## this is source\n```\n\n## Запрос\nquestion"
        let tabs = TurnPresentation.sections(text)
        #expect(tabs.count == 2)
        #expect(tabs.first?.body.contains("## this is source") == true)
    }
}
