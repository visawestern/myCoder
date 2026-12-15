import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Критерии приёмки: внутренняя модель задаёт их до работы, удалённая видит
/// их в паке, приёмщик проверяет ответ по ним (оркестрация, 2026-12-15).
@Suite("Критерии приёмки от планировщика до пака")
struct AcceptanceCriteriaPipelineTests {

    @Test("парсер принимает критерии и режет их до шести")
    func parserKeepsAtMostSix() throws {
        let items = (1...8).map { "\"критерий \($0)\"" }.joined(separator: ",")
        let plan = try LocalQueryPlanParser.parse(#"{"intent":"fix","acceptance":["# + items + "]}")
        #expect(plan.acceptance.count == LocalQueryPlanParser.maxAcceptance)
        #expect(plan.acceptance.first == "критерий 1")
        #expect(!plan.isEmpty)
    }

    @Test("код в критерии отвергает план целиком, как в вопросах")
    func codeInAcceptanceIsRejected() {
        #expect(throws: LocalQueryPlanError.self) {
            _ = try LocalQueryPlanParser.parse(#"{"acceptance":["func a() { }"]}"#)
        }
    }

    @Test("критерии переживают сверку с контекстом и попадают в пак")
    func criteriaReachThePack() {
        let plan = LocalQueryPlan(intent: .fix, terms: [], symbols: [], files: [], memoryTags: [],
                                  acceptance: ["регрессионный тест на баг добавлен и проходит"])
        let resolved = LocalQueryPlanParser.resolve(plan, context: LocalPlannerContext(entities: [], memoryTags: []))
        #expect(resolved.plan.acceptance == plan.acceptance)

        let pack = TurnContextCompiler.compile(
            message: "почини загрузку",
            board: ContextBoard(projectPath: "/nonexistent", entries: [], builtAt: Date()),
            projectRoot: "/nonexistent",
            localPlan: LocalQueryPlanResult(plan: resolved.plan, status: .local(model: "test"), dropped: [])
        )
        #expect(pack.text.contains("## Критерии приёмки\n- регрессионный тест на баг добавлен и проходит"))
        #expect(TurnContextCompiler.acceptanceCriteria(inAudit: pack.auditText) == plan.acceptance)
    }
}
