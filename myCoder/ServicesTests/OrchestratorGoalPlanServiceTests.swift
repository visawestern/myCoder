import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Достраивание пустого плана активной цели через внутреннюю модель
/// (owner report 2026-12-06: «план пуст» при живой цели).
@Suite("OrchestratorGoalPlanService — достраивание пустого плана")
struct OrchestratorGoalPlanServiceTests {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-orch-plan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func goal(plan: [UserGoal.PlanItem] = []) -> UserGoal {
        UserGoal(id: UUID(), title: "Сделать сканер уязвимостей", plan: plan,
                 state: .active, createdAt: Date(), updatedAt: Date())
    }

    private static func item(_ title: String) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: .todo, note: nil)
    }

    @Test("Пустой план достраивается декомпозицией названия и сохраняется")
    func healsEmptyPlan() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = goal()
        try GoalStore.save([goal], homeDirectory: home)

        let changed = await OrchestratorGoalPlanService.healEmptyPlan(
            of: goal, language: .russian, homeDirectory: home,
            planner: { title, _ in
                #expect(title == "Сделать сканер уязвимостей")
                return [Self.item("Шаг 1"), Self.item("Шаг 2")]
            })
        #expect(changed)

        let reloaded = GoalStore.load(homeDirectory: home)
        #expect(reloaded.first?.plan.map(\.title) == ["Шаг 1", "Шаг 2"])
        #expect(reloaded.first?.plan.allSatisfy { $0.status == .todo } == true)
    }

    @Test("Непустой план не трогается и планер не вызывается")
    func nonEmptyPlanUntouched() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let existing = [Self.item("Уже есть")]
        let goal = goal(plan: existing)
        try GoalStore.save([goal], homeDirectory: home)

        var plannerCalled = false
        let changed = await OrchestratorGoalPlanService.healEmptyPlan(
            of: goal, language: .english, homeDirectory: home,
            planner: { _, _ in plannerCalled = true; return [Self.item("Новый")] })
        #expect(!changed)
        #expect(!plannerCalled)
        #expect(GoalStore.load(homeDirectory: home).first?.plan.count == 1)
    }

    @Test("Пустая декомпозиция не затирает цель и возвращает false")
    func emptyDecompositionKeepsEmptyPlan() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = goal()
        try GoalStore.save([goal], homeDirectory: home)

        let changed = await OrchestratorGoalPlanService.healEmptyPlan(
            of: goal, language: .russian, homeDirectory: home,
            planner: { _, _ in [] })
        #expect(!changed)
        #expect(GoalStore.load(homeDirectory: home).first?.plan.isEmpty == true)
    }
}
