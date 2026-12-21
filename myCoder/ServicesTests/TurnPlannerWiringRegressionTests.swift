import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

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

    @Test func viewSendWiring() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("semanticTerms:"))
        // Direct API sends the finalized instructions as a separate system message.
        // The bound context preparation and per-role route still use the same text.
        #expect(source.contains("let sysPrompt = instruction.text"))
        #expect(source.contains("systemPrompt: sysPrompt"))
        #expect(source.contains("preparation: preparation, instruction: instruction"))
        #expect(source.contains("request: TurnDelivery.withSystem(sysPrompt, modelText: preparation.modelText)"))
        #expect(source.contains("systemPrompt: instruction.text, priorTurns: prior, userText: modelText"))
    }
    @Test func modelQuestionsReachTheMainModelPack() {
        let plan = LocalQueryPlan(intent: .refactor, terms: [], symbols: [], files: [], memoryTags: [], questions: ["Is the folder picker still needed?"], skills: [])
        let pack = TurnContextCompiler.compile(message: "Move frames to memory", board: .init(projectPath: "", entries: [], builtAt: .distantPast), projectRoot: "", localPlan: .init(plan: plan, status: .local(model: "internal-test"), dropped: []))
        #expect(pack.text.contains("Is the folder picker still needed?"))
        #expect(TurnPresentation.sections(pack.auditText).last?.title == "Запрос")
    }
}
