import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Turn model and retrieval integration")
struct TurnPlannerWiringRegressionTests {
    @Test("The planner receives the current task sources, or an explicit graph gap",
          arguments: [false, true])
    func plannerContextUsesActualTaskSources(graphFails: Bool) throws {
        enum GraphUnavailable: Error { case fixture }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("planner-sources-\(UUID().uuidString)", isDirectory: true)
        let skillsRoot = root.appendingPathComponent("skills", isDirectory: true)
        let skill = skillsRoot.appendingPathComponent("fixture-display", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: skill, withIntermediateDirectories: true)
        try "SKILL_FIXTURE".write(to: skill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "RULE_FIXTURE".write(to: root.appendingPathComponent("PERCH.md"), atomically: true, encoding: .utf8)
        let board = ContextBoard(projectPath: root.path, entries: [], builtAt: .distantPast)
        let message = "Locate meadow labels"
        let records = [FileIndexRecord(path: "Labels.swift", hash: "fixture", size: 1, lastModified: 0, language: "swift")]
        let memories = [ProjectMemoryChunk(id: "m", projectID: root.path, kind: "fact",
                                          text: "Meadow labels: MEMORY_FIXTURE", files: [], tags: ["meadow"],
                                          createdAt: 0, updatedAt: 0)]
        let ledger = TaskLedger(sessionID: "fixture", projectPath: root.path, constraints: ["LEDGER_FIXTURE"],
                                decisions: [], entities: [], artifacts: [], openQuestions: [], coverage: [],
                                sourceMessageIDs: [], updatedAt: 0)
        let history = [ChatHistoryBuilder.Turn(role: "user", content: "Where is HISTORY_FIXTURE?", isFinished: true),
                       ChatHistoryBuilder.Turn(role: "assistant", content: "On the display.", isFinished: true)]
        var graphCalls = 0
        let context = TurnContextPlanningService.buildContext(
            message: message, board: board, memories: memories, records: records, priorTurns: history,
            ledger: ledger, focusFiles: [], skillsRoot: skillsRoot,
            buildGraph: { path, query, inputs in
                graphCalls += 1
                #expect(path == root.path)
                #expect(query == message)
                #expect(inputs == records)
                if graphFails { throw GraphUnavailable.fixture }
                return "GRAPH_FIXTURE"
            })
        #expect(graphCalls == 1)
        let prompt = LocalPlannerPromptBuilder.build(message: message, context: context).user
        for marker in [message, "HISTORY_FIXTURE", "MEMORY_FIXTURE", "LEDGER_FIXTURE", "RULE_FIXTURE", "SKILL_FIXTURE"] {
            #expect(prompt.contains(marker), "The planner payload lost \(marker)")
        }
        #expect(context.skillIDs == ["fixture-display"])
        #expect(prompt.contains("Installed skill ids (select only from this catalog):\n- fixture-display"))
        #expect(prompt.contains("GRAPH_FIXTURE") == !graphFails)
        #expect(prompt.contains("Граф недоступен") == graphFails)
    }

    @Test("Actual compiler, direct body and routed joined request retain the same final instruction and authored bytes")
    func actualDirectAndRoutedAssembly() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("wire-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = DatabaseManager.createInMemory()
        let prompt = "Review Swift pagination e\u{0301}"
        let ownerRules = "Exact fixture owner rule"
        let instruction = TurnDelivery.build(route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1",
            apiKey: nil, model: "fixture"), userRules: ownerRules, projectRoot: root.path, isProject: true,
            agentMode: .plan, homeDirectory: root, message: prompt, archive: .disabled, contextMode: .pointContext)
        let board = ContextBoard(projectPath: root.path, entries: [], builtAt: .distantPast)
        let semantic = LocalQueryPlan(intent: .review, terms: ["pagination"], symbols: [], files: [], memoryTags: [],
            questions: ["Fixture question from current planner"], skills: [])
        let context = SendContextPreparationLogic.prepare(message: prompt, records: [], projectPath: root.path,
            isEnabled: true, localPlan: .init(plan: semantic, status: .local(model: "fixture"), dropped: []),
            board: board, isPlanMode: true, systemPrompt: instruction.text, hasTaskInstructions: true,
            toolNames: instruction.contract.names, skillsDirectory: nil, graphRead: .owned(database: db, scope: nil),
            language: .english)
        let pack = try #require(context.pack)
        #expect(pack.systemPrompt?.utf8.elementsEqual(instruction.text.utf8) == true)
        #expect(pack.sections.filter { $0.title == ContextDeduplication.requestTitle }.map { Data($0.body.utf8) }
            == [Data(prompt.utf8)])
        #expect(context.modelText.contains("Fixture question from current planner"))
        let direct = ChatHistoryBuilder.messages(systemPrompt: instruction.text, priorTurns: [],
            userText: context.modelText, parts: MessagePartsBuilder.build(text: context.modelText, files: [], images: []))
        #expect(direct.map(\.role) == ["system", "user"])
        #expect(direct.first?.content.utf8.elementsEqual(instruction.text.utf8) == true)
        #expect(direct.last?.content.utf8.elementsEqual(context.modelText.utf8) == true)
        #expect(!context.modelText.contains(ownerRules))
        let body = DirectChatClient.requestBody(model: "fixture", messages: direct, stream: true,
            tools: instruction.contract.nativeTools(supported: true))
        #expect(body.objectValue?["messages"] == .array(direct.map { $0.openAIWireJSON() }))
        let routed = TurnDelivery.withSystem(instruction.text, modelText: context.modelText, language: .english)
        #expect(routed.utf8.elementsEqual(pack.auditText.utf8))
        #expect(routed.contains(ownerRules) && routed.utf8.suffix(context.modelText.utf8.count)
            .elementsEqual(context.modelText.utf8))
        // The mounted Native actual physical send and the cold graph semantic
        // impact regression cover the real transports and graph dependencies.
    }
    @Test func modelQuestionsReachTheMainModelPack() {
        let plan = LocalQueryPlan(intent: .refactor, terms: [], symbols: [], files: [], memoryTags: [], questions: ["Is the folder picker still needed?"], skills: [])
        let pack = TurnContextCompiler.compile(message: "Move frames to memory", board: .init(projectPath: "", entries: [], builtAt: .distantPast), projectRoot: "", localPlan: .init(plan: plan, status: .local(model: "internal-test"), dropped: []))
        #expect(pack.text.contains("Is the folder picker still needed?"))
        #expect(TurnPresentation.sections(pack.auditText).last?.title == "Запрос")
    }
}
