import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Goal progress presentation")
struct GoalProgressPresentationLogicTests {

    private func item(_ title: String, _ status: UserGoal.PlanItem.Status) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: status)
    }

    @Test("an empty plan has no progress line")
    func empty() {
        #expect(GoalProgressPresentationLogic.progress(plan: []) == nil)
    }

    @Test("progress counts done steps and the next wave")
    func mixed() {
        let plan = [
            item("a", .done),
            item("b", .todo),
            item("c", .todo),
            item("d", .blocked),
        ]
        let progress = GoalProgressPresentationLogic.progress(plan: plan, maxItemsPerWave: 1)
        #expect(progress == GoalWaveProgress(
            done: 1, total: 4, waveIndex: 1, waveCount: 2, nextStepTitle: "b"))
    }

    @Test("a finished plan has no next wave")
    func finished() {
        let progress = GoalProgressPresentationLogic.progress(
            plan: [item("a", .done), item("b", .done)])
        #expect(progress?.waveIndex == 0)
        #expect(progress?.waveCount == 0)
        #expect(progress?.nextStepTitle == nil)
    }
}
