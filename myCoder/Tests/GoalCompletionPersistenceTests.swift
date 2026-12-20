import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderUI

@MainActor
@Suite("6.2 · Goal completion notes preserve the current plan (F-GO-4)")
struct GoalCompletionPersistenceTests {
    @Test("The actual completion action merges the evaluation into a freshly loaded plan",
          arguments: [false, true])
    func concurrentPlanChangesSurvive(reopenDeficient: Bool) throws {
        try #require(TestRunDetector.isRunningTests)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("completion-plan-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let original = UserGoal(title: "Fixture", plan: [
            .init(title: "Accepted", status: .done),
            .init(title: "Needs rework", status: .done),
            .init(title: "Removed", status: .done),
        ], state: .active)
        let neighbor = UserGoal(title: "Other chat", plan: [.init(title: "Needs rework", status: .done)])
        try GoalStore.save([original, neighbor], homeDirectory: home)
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: original.plan,
            report: GoalCompletionReport(items: [
                .init(title: "Accepted", done: true, quality: 99, defects: []),
                .init(title: "Needs rework", done: true, quality: 50, defects: ["Fixture defect"]),
                .init(title: "Removed", done: true, quality: 99, defects: []),
            ]))

        // Deterministic interleaving: another writer commits after the
        // evaluator captured its plan but before the host applies its result.
        let newItem = UserGoal.PlanItem(title: "New item", status: .blocked, note: "Keep this",
                                       subtasks: [.init(title: "New detail", status: .todo)])
        try #require(try GoalStore.mutate(id: original.id, homeDirectory: home) { goal in
            goal.plan.removeLast()
            goal.plan.swapAt(0, 1)
            goal.plan[0].status = .inProgress
            goal.plan[1].note = "Concurrent human note"
            goal.plan.append(newItem)
        })

        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
        ChatPanelView(databaseBridge: bridge).applyCompletionNotes(
            evaluation: evaluation, goal: original, home: home, reopenDeficient: reopenDeficient)

        let disk = GoalStore.load(homeDirectory: home)
        let stored = try #require(disk.first { $0.id == original.id })
        let other = try #require(disk.first { $0.id == neighbor.id })
        #expect(stored.plan == [
            .init(title: "Needs rework", status: reopenDeficient ? .todo : .inProgress,
                  note: "качество 50/100: Fixture defect"),
            .init(title: "Accepted", status: .done, note: "Concurrent human note"),
            newItem,
        ])
        #expect(other.plan == neighbor.plan)
    }
}
