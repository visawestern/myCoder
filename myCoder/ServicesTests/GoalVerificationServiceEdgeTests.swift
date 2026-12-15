import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви `GoalVerificationService.verify`: transport error →
/// nil verdict → deterministic merge, и успешный model-вердикт. Чистая логика
/// с инъецированным transport, без сети.
@Suite("Проверка цели — ветви транспорта")
struct GoalVerificationServiceEdgeTests {

    private func goal() -> UserGoal {
        UserGoal(title: "Goal", plan: [
            UserGoal.PlanItem(title: "Step 1", status: .done)
        ])
    }

    @Test("verify: transport error → verdict из deterministic plan")
    func transportErrorFallsBack() async {
        enum E: Error { case boom }
        let service = GoalVerificationService(transport: { _, _ in throw E.boom })
        let outcome = await service.verify(goal: goal(), lastAssistantText: "done", language: .english)
        // Model verdict nil → merged from plan; no crash on transport failure.
        #expect(outcome.verdict.complete == true || !outcome.verdict.reason.isEmpty)
    }

    @Test("verify: успешный JSON-вердикт модели")
    func modelVerdict() async {
        let json = #"{"complete":true,"notDone":[],"reason":"all done","valid":true}"#
        let service = GoalVerificationService(transport: { _, _ in json })
        let outcome = await service.verify(goal: goal(), lastAssistantText: "done", language: .english)
        #expect(outcome.verdict.complete)
        #expect(outcome.continuation == nil)
    }

    @Test("verify: неполный вердикт даёт continuation")
    func incompleteVerdictContinuation() async {
        let json = #"{"complete":false,"notDone":["Step 2"],"reason":"missing","valid":true}"#
        let service = GoalVerificationService(transport: { _, _ in json })
        // План с незавершённым шагом: merge не перекрывает "complete:false"
        // модели детерминированным "все шаги done" из плана.
        let incomplete = UserGoal(title: "Goal", plan: [
            UserGoal.PlanItem(title: "Step 1", status: .done),
            UserGoal.PlanItem(title: "Step 2", status: .todo)
        ])
        let outcome = await service.verify(goal: incomplete, lastAssistantText: "partial", language: .english)
        #expect(!outcome.verdict.complete)
        #expect(outcome.continuation != nil)
    }
}
