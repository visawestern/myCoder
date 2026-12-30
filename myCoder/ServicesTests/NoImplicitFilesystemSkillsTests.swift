import Foundation
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderServices

@Suite("Automatic context never discovers installed filesystem skills")
struct NoImplicitFilesystemSkillsTests {
    private let body = "Swift pagination fixture: UNTRUSTED_SKILL_BODY_MARKER"
    private let skillID = "swift-pagination-untrusted-fixture"

    @Test("Default real planner and compiler reject installed skill selection; explicit owned fixtures still work")
    func noImplicitDiscovery() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("no-implicit-skills-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let skills = MyCoderPaths.skillsDir(homeDirectory: home)
        let skill = skills.appendingPathComponent(skillID, isDirectory: true)
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try Data(body.utf8).write(to: skill.appendingPathComponent("SKILL.md"))
        let project = home.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let db = DatabaseManager.createInMemory()
        let board = ContextBoard(projectPath: project.path, entries: [], builtAt: .distantPast)
        let prompt = "Review Swift pagination"
        let noReads = Mutex(0)
        let context = TurnContextPlanningService.buildContext(message: prompt, board: board, memories: [],
            records: [], priorTurns: [], ledger: nil, focusFiles: [], skillsRoot: nil,
            graphRead: .owned(database: db, scope: nil), readExplicitSkills: { url in
                noReads.withLock { $0 += 1 }
                return TurnEvidence.skillCatalog(directory: url)
            })
        #expect(context.skillIDs.isEmpty && noReads.withLock { $0 } == 0)
        let reply = "{\"terms\":[\"pagination\"],\"skills\":[\"\(skillID)\"]}"
        let sent = Mutex<[DirectChatMessage]>([])
        let defaultPlan = await TurnContextPlanningService.plan(message: prompt, board: board, memories: [], records: [],
            priorTurns: [], ledger: nil, graphRead: .owned(database: db, scope: nil), complete: { messages in
                sent.withLock { $0 = messages }
                return reply
            })
        let request = sent.withLock { $0.map(\.content).joined(separator: "\n") }
        #expect(!request.contains(skillID) && !request.contains("UNTRUSTED_SKILL_BODY_MARKER"))
        #expect(defaultPlan.plan?.skills.isEmpty != false)
        #expect(defaultPlan.dropped.contains("skill:" + skillID))
        // The exact same synthetic installed file is visible only when a test or
        // explicit authorized caller injects that directory.
        let explicit = TurnContextPlanningService.buildContext(message: prompt, board: board, memories: [],
            records: [], priorTurns: [], ledger: nil, focusFiles: [], skillsRoot: skills,
            graphRead: .owned(database: db, scope: nil), readExplicitSkills: { url in
                noReads.withLock { $0 += 1 }
                return TurnEvidence.skillCatalog(directory: url)
            })
        #expect(explicit.skillIDs == [skillID] && noReads.withLock { $0 } == 1)
        #expect(LocalPlannerPromptBuilder.build(message: prompt, context: explicit).user.contains(body))
        let modelPlan = LocalQueryPlan(intent: .review, terms: ["pagination"], symbols: [], files: [],
            memoryTags: [], questions: [], skills: [skillID])
        let selected = LocalQueryPlanResult(plan: modelPlan, status: .local(model: "fixture"), dropped: [])
        let automatic = TurnContextCompiler.compile(message: prompt, board: board, projectRoot: project.path,
            localPlan: selected, systemPrompt: "Owned fixture", hasTaskInstructions: true,
            skillsDirectory: nil, records: [], graphRead: .owned(database: db, scope: nil), language: .english)
        #expect(!automatic.auditText.contains(body) && !automatic.auditText.contains(skillID))
        let explicitPack = TurnContextCompiler.compile(message: prompt, board: board, projectRoot: project.path,
            localPlan: selected, systemPrompt: "Owned fixture", hasTaskInstructions: true,
            skillsDirectory: skills, records: [], graphRead: .owned(database: db, scope: nil), language: .english)
        #expect(explicitPack.auditText.contains(body))
        // The actual TurnDelivery host no longer enumerates installed skill
        // names even when the synthetic home has a real skill directory.
        #expect(AgentResourcesLoader.loadSkills(homeDirectory: home).map(\.id) == [skillID])
        let system = TurnDelivery.build(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
            apiKey: nil, model: "fixture"), userRules: "Owner fixture", projectRoot: project.path, isProject: true,
            agentMode: .build, homeDirectory: home, message: prompt, archive: .disabled, contextMode: .pointContext)
        #expect(!system.text.contains(skillID) && !system.text.contains(body))
        #expect(system.text.contains("Owner fixture"))
    }

    @Test("Automatic skill-stage report never presents a fictitious directory or catalogue search")
    func localizedDisabledStage() {
        let query = PointContextQueryLogic.bounded(message: "Swift pagination",
            plan: ContextQueryPlanner.plan(for: "Swift pagination"))
        let en = ContextActionText.compilerStageRequest(.skills, message: "Swift pagination", query: query,
            skillsDirectoryPath: nil, indexedFileCount: 0, language: .english)
        let ru = ContextActionText.compilerStageRequest(.skills, message: "Swift pagination", query: query,
            skillsDirectoryPath: nil, indexedFileCount: 0, language: .russian)
        #expect(en == "Project rules; automatic filesystem skill lookup is disabled.")
        #expect(ru == "Правила проекта; автоматический поиск скиллов в файловой системе отключён.")
        let labels = AppLanguage.allCases.map { language in
            ContextActionText.compilerStageRequest(.skills, message: "Swift pagination", query: query,
                skillsDirectoryPath: nil, indexedFileCount: 0, language: language)
        }
        #expect(Set(labels).count == AppLanguage.allCases.count)
    }
}
