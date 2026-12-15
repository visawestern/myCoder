import Testing
import Foundation
import Dispatch
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// R4 (2026-12-09): рассинхрон плана цели и плана чата.
///
/// Инварианты: merge никогда не выбрасывает пункты плана цели, не откатывает
/// прогресс, парсит дубликаты по порядку и идемпотентен; план цели
/// проецируется в шаги панели; complete-план закрывает цель, а не крутит
/// верификацию; конкурентные мутации goals.json не теряют обновления.
@Suite("План цели ↔ план чата — сходимость")
struct GoalPlanReconciliationTests {

    private func item(_ title: String,
                      _ status: UserGoal.PlanItem.Status = .todo,
                      subtasks: [UserGoal.PlanItem] = []) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: status, note: nil, subtasks: subtasks)
    }

    // MARK: - merge

    @Test("merge не выбрасывает пункты цели, которых нет в todo")
    func mergeKeepsGoalOnlyItems() {
        let existing = [item("План оркестратора"), item("Выполнено", .done)]
        let synced = [item("todo пункт", .inProgress)]
        let merged = GoalPlanSyncLogic.merged(existing: existing, synced: synced)
        #expect(merged.map(\.title) == ["План оркестратора", "Выполнено", "todo пункт"])
        #expect(merged[1].status == .done)
        #expect(merged[2].status == .inProgress)
    }

    @Test("merge не откатывает done к todo из устаревшего чеклиста")
    func mergeDoesNotDowngrade() {
        let merged = GoalPlanSyncLogic.merged(
            existing: [item("Шаг", .done)],
            synced: [item("Шаг", .todo)])
        #expect(merged.first?.status == .done)
    }

    @Test("merge поднимает статус вверх")
    func mergeUpgrades() {
        let merged = GoalPlanSyncLogic.merged(
            existing: [item("Шаг", .todo)],
            synced: [item("Шаг", .done)])
        #expect(merged.first?.status == .done)
    }

    @Test("дубликаты заголовков парятся по порядку")
    func mergePairsDuplicatesInOrder() {
        let existing = [item("Тест", .todo), item("Тест", .todo)]
        let synced = [item("Тест", .done), item("Тест", .inProgress)]
        let merged = GoalPlanSyncLogic.merged(existing: existing, synced: synced)
        #expect(merged.map(\.status) == [.done, .inProgress])
    }

    @Test("заголовки сопоставляются без регистра и лишних пробелов")
    func mergeNormalizesTitles() {
        let merged = GoalPlanSyncLogic.merged(
            existing: [item("Fix   The Bug", .todo)],
            synced: [item(" fix the bug ", .done)])
        #expect(merged.count == 1)
        #expect(merged.first?.status == .done)
        #expect(merged.first?.title == "Fix   The Bug")
    }

    @Test("merge идемпотентен")
    func mergeIdempotent() {
        let existing = [item("A", .todo, subtasks: [item("A1")]), item("B", .inProgress)]
        let synced = [item("B", .done), item("C", .todo), item("A1", .done)]
        let once = GoalPlanSyncLogic.merged(existing: existing, synced: synced)
        let twice = GoalPlanSyncLogic.merged(existing: once, synced: synced)
        #expect(once == twice)
    }

    @Test("подшаги сохраняются и получают статусы")
    func mergeKeepsSubtasks() {
        let existing = [item("Пункт", .todo, subtasks: [item("Подшаг 1"), item("Подшаг 2")])]
        let synced = [item("Подшаг 1", .done), item("Подшаг 2", .inProgress)]
        let merged = GoalPlanSyncLogic.merged(existing: existing, synced: synced)
        #expect(merged.count == 1)
        #expect(merged[0].subtasks.map(\.status) == [.done, .inProgress])
    }

    // MARK: - Проекция в чат

    @Test("план → шаги панели: статусы переводятся")
    func stepsMapping() {
        let steps = GoalPlanSyncLogic.steps(from: [
            item("Готово", .done), item("В работе", .inProgress),
            item("Ждёт", .todo), item("Заблокировано", .blocked),
        ])
        #expect(steps.map(\.status) == [.completed, .inProgress, .waiting, .waiting])
        #expect(steps.map(\.title) == ["Готово", "В работе", "Ждёт", "Заблокировано"])
    }

    @Test("projectToChat: привязанная цель даёт шаги, непривязанная — пусто")
    func projection() {
        let home = FileManager.default.temporaryDirectory
        let goal = UserGoal(title: "Цель", plan: [item("Шаг", .done)], state: .active,
                            createdAt: Date(), updatedAt: Date(), chatID: "chat-1")
        let steps = GoalPlanSyncService.projectToChat(goal: goal, homeDirectory: home)
        #expect(steps.map(\.title) == ["Шаг"])
        #expect(steps.first?.status == .completed)

        let unbound = UserGoal(title: "Цель", plan: [item("Шаг")], state: .active,
                               createdAt: Date(), updatedAt: Date())
        #expect(GoalPlanSyncService.projectToChat(goal: unbound, homeDirectory: home).isEmpty)
    }

    // MARK: - Решение после хода

    @Test("complete-план закрывает цель, а не запускает верификацию")
    func verificationDecision() {
        #expect(GoalCyclePolicy.verificationDecision(
            hasActiveGoal: false, planIsComplete: true) == .noGoal)
        #expect(GoalCyclePolicy.verificationDecision(
            hasActiveGoal: true, planIsComplete: true) == .closeGoal)
        #expect(GoalCyclePolicy.verificationDecision(
            hasActiveGoal: true, planIsComplete: false) == .verify)
    }
}

/// R4/R8: конкурентные мутации goals.json не теряют обновления.
@Suite("GoalStore — сериализованные мутации")
struct GoalStoreConcurrencyTests {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-goal-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("200 конкурентных инкрементов дают ровно 200")
    func concurrentIncrements() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = UserGoal(
            id: UUID(),
            title: "Цель",
            plan: [UserGoal.PlanItem(title: "шаг", status: .todo, note: "0")],
            state: .active,
            createdAt: Date(),
            updatedAt: Date())
        try GoalStore.save([goal], homeDirectory: home)

        let iterations = 200
        DispatchQueue.concurrentPerform(iterations: iterations) { _ in
            _ = try? GoalStore.mutate(id: goal.id, homeDirectory: home) { stored in
                let current = Int(stored.plan.first?.note ?? "0") ?? 0
                stored.plan[0].note = String(current + 1)
            }
        }
        let final = GoalStore.load(homeDirectory: home).first?.plan.first?.note
        #expect(final == String(iterations),
                "потеряны обновления: \(final ?? "nil") из \(iterations)")
    }
}
