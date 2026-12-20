import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@MainActor
@Suite("Turn model and retrieval integration")
struct TurnPlannerWiringRegressionTests {
    @Test func plannerContextUsesActualTaskSources() throws {
        let source = try RepoRoot.chatPanelSourceText
        let planner = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/TurnContextPlanningService.swift")
        #expect(planner.contains("taskContext:"))
        #expect(planner.contains("graphContext:"))
        #expect(planner.contains("skillIDs:"))
        #expect(source.contains("semanticTerms:"))
        let prepare = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+DirectSend.swift")
        let direct = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+DirectOpenAI.swift")
        // Direct API sends the finalized instructions as a separate system message.
        // The bound context preparation and per-role route still use the same text.
        #expect(prepare.contains("let sysPrompt = instruction.text"))
        #expect(prepare.contains("systemPrompt: sysPrompt"))
        #expect(prepare.contains("preparation: preparation, instruction: instruction"))
        #expect(prepare.contains("request: TurnDelivery.withSystem(sysPrompt, modelText: preparation.modelText)"))
        #expect(direct.contains("systemPrompt: instruction.text, priorTurns: prior, userText: modelText"))
    }
    @Test func modelQuestionsReachTheMainModelPack() {
        let plan = LocalQueryPlan(intent: .refactor, terms: [], symbols: [], files: [], memoryTags: [], questions: ["Is the folder picker still needed?"], skills: [])
        let pack = TurnContextCompiler.compile(message: "Move frames to memory", board: .init(projectPath: "", entries: [], builtAt: .distantPast), projectRoot: "", localPlan: .init(plan: plan, status: .local(model: "internal-test"), dropped: []))
        #expect(pack.text.contains("Is the folder picker still needed?"))
        #expect(TurnPresentation.sections(pack.auditText).last?.title == "Запрос")
    }
}
