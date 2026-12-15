import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("GoalPlanStatusLogicPure")
struct GoalPlanStatusLogicPureTests {
    private func item(_ title: String, _ status: UserGoal.PlanItem.Status) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: status, note: nil)
    }

    @Test("ready: пустой план → false")
    func readyEmpty() {
        #expect(!GoalPlanStatusLogic.ready([]))
    }

    @Test("ready: непустой план → true")
    func readyNonEmpty() {
        #expect(GoalPlanStatusLogic.ready([item("a", .todo)]))
    }

    @Test("isComplete: пустой → false")
    func completeEmpty() {
        #expect(!GoalPlanStatusLogic.isComplete([]))
    }

    @Test("isComplete: все done → true")
    func completeAllDone() {
        #expect(GoalPlanStatusLogic.isComplete([item("a", .done), item("b", .done)]))
    }

    @Test("isComplete: есть todo → false")
    func completeWithTodo() {
        #expect(!GoalPlanStatusLogic.isComplete([item("a", .done), item("b", .todo)]))
    }

    @Test("notDoneItems: фильтрует done")
    func notDoneItems() {
        let plan = [item("a", .done), item("b", .todo), item("c", .blocked)]
        #expect(GoalPlanStatusLogic.notDoneItems(plan) == ["b", "c"])
    }

    @Test("notDoneItems: все done → пусто")
    func notDoneItemsEmpty() {
        #expect(GoalPlanStatusLogic.notDoneItems([item("a", .done)]).isEmpty)
    }

    @Test("notDoneReason: пустой → пустая строка")
    func notDoneReasonEmpty() {
        #expect(GoalPlanStatusLogic.notDoneReason([item("a", .done)]) == "")
    }

    @Test("notDoneReason: склейка через ; ")
    func notDoneReasonJoin() {
        let plan = [item("a", .todo), item("b", .blocked)]
        #expect(GoalPlanStatusLogic.notDoneReason(plan) == "a; b")
    }

    @Test("maxAutoContinues = 5")
    func maxAuto() {
        #expect(GoalPlanStatusLogic.maxAutoContinues == 5)
    }
}
