import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Ленивые подпланы пунктов плана (owner directive 2026-12-07): пункт при
/// активации декомпозируется внутренней моделью в подшаги; подшаги живут
/// внутри пункта, рендерятся вложенно, вердикт адвоката и синхронизация
/// todo их не теряют.
@Suite("Goal subplans — ленивая декомпозиция пунктов плана")
struct GoalSubplanTests {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-subplan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func item(_ title: String, status: UserGoal.PlanItem.Status = .todo,
                      subtasks: [UserGoal.PlanItem] = []) -> UserGoal.PlanItem {
        var copy = UserGoal.PlanItem(title: title, status: status, note: nil)
        copy.subtasks = subtasks
        return copy
    }

    // MARK: - Backward-compatible Codable

    @Test("Старый JSON плана без subtasks читается с пустыми подшагами")
    func legacyJSONWithoutSubtasksDecodes() throws {
        let json = #"{"title":"Шаг 1","status":"todo","note":null}"#
        let decoded = try JSONDecoder().decode(UserGoal.PlanItem.self, from: Data(json.utf8))
        #expect(decoded.title == "Шаг 1")
        #expect(decoded.subtasks.isEmpty)
    }

    @Test("Подшаги round-trip через Codable")
    func subtasksRoundTrip() throws {
        let parent = item("Пункт", subtasks: [item("Подшаг"), item("Подшаг 2", status: .done)])
        let data = try JSONEncoder().encode(parent)
        let decoded = try JSONDecoder().decode(UserGoal.PlanItem.self, from: data)
        #expect(decoded == parent)
    }

    // MARK: - Prompt rendering

    @Test("Полный промпт рисует подшаги вложенно ровно один раз")
    func fullPromptRendersSubtasksNested() {
        let goal = UserGoal(
            title: "Сканер",
            plan: [item("Инспекция", status: .inProgress,
                        subtasks: [item("Прочитать web.rs"), item("Прочитать meta.json", status: .done)])],
            state: .active)
        let prompt = GoalPromptBuilder.fullPrompt(goal: goal, language: .russian)
        #expect(prompt.contains("1. [in_progress] Инспекция"))
        #expect(prompt.contains("1.1. [todo] Прочитать web.rs"))
        #expect(prompt.contains("1.2. [done] Прочитать meta.json"))
        #expect(prompt.components(separatedBy: "Прочитать web.rs").count == 2)
    }

    @Test("Verification user рисует подшаги вложенно")
    func verificationUserRendersSubtasks() {
        let goal = UserGoal(
            title: "Сканер",
            plan: [item("Инспекция", subtasks: [item("Прочитать web.rs")])],
            state: .active)
        let user = GoalVerificationPromptBuilder.verificationUser(
            goal: goal, lastAssistantText: "ok", language: .english)
        #expect(user.contains("Прочитать web.rs"))
        #expect(user.components(separatedBy: "Прочитать web.rs").count == 2)
    }

    // MARK: - Verdict application

    @Test("Complete-вердикт закрывает подшаги вместе с пунктом")
    func completeVerdictClosesSubtasks() {
        let plan = [item("Пункт", subtasks: [item("Подшаг")])]
        let verdict = GoalVerdict(complete: true, notDone: [], reason: "", valid: true)
        let updated = GoalRunner.updatedPlan(plan, verdict: verdict)
        #expect(updated.first?.status == .done)
        #expect(updated.first?.subtasks.first?.status == .done)
    }

    @Test("Неготовый пункт сохраняет статусы подшагов; готовый закрывает их")
    func verdictPreservesSubtasksOfNotDone() {
        let plan = [
            item("Текущий", status: .inProgress, subtasks: [item("Подшаг", status: .done)]),
            item("Следующий", subtasks: [item("Подшаг 2")]),
        ]
        let verdict = GoalVerdict(complete: false, notDone: ["Текущий"], reason: "x", valid: true)
        let updated = GoalRunner.updatedPlan(plan, verdict: verdict)
        #expect(updated[0].status == .inProgress)
        #expect(updated[0].subtasks.first?.status == .done, "подшаги неготового пункта не трогаем")
        #expect(updated[1].status == .done, "пункт вне notDone закрыт вердиктом")
        #expect(updated[1].subtasks.first?.status == .done)
    }

    // MARK: - Todo sync merge

    @Test("Синхронизация todo не теряет подшаги: статусы мержатся по названиям")
    func todoSyncPreservesHierarchy() {
        let existing = [
            item("Пункт 1", subtasks: [item("Подшаг 1"), item("Подшаг 2")]),
            item("Пункт 2"),
        ]
        let synced = [
            item("Пункт 1", status: .inProgress),
            item("Подшаг 1", status: .done),
            item("Подшаг 2", status: .inProgress),
            item("Пункт 2", status: .todo),
        ]
        let merged = GoalPlanSyncLogic.merged(existing: existing, synced: synced)
        #expect(merged.count == 2)
        #expect(merged[0].status == .inProgress)
        #expect(merged[0].subtasks.map(\.title) == ["Подшаг 1", "Подшаг 2"])
        #expect(merged[0].subtasks.map(\.status) == [.done, .inProgress])
        #expect(merged[1].title == "Пункт 2")
    }

    @Test("Без подшагов синхронизация больше не выбрасывает пункты цели")
    func todoSyncKeepsGoalOnlyItemsWithoutSubtasks() {
        // Контракт изменён 2026-12-09: прежняя «замена» стирала план
        // оркестратора очередным todo_write — это и был рассинхрон плана
        // цели и плана чата. Теперь объединение, новые пункты в конце.
        let existing = [item("Старый пункт")]
        let synced = [item("Новый todo", status: .done)]
        let merged = GoalPlanSyncLogic.merged(existing: existing, synced: synced)
        #expect(merged.map(\.title) == ["Старый пункт", "Новый todo"])
        #expect(merged.last?.status == .done)
    }

    // MARK: - Lazy generation

    @Test("ensureSubplan декомпозирует пункт без подшагов и сохраняет в стор")
    func ensureSubplanGeneratesAndPersists() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = UserGoal(id: UUID(), title: "Сканер",
                            plan: [item("Инспекция")], state: .active,
                            createdAt: Date(), updatedAt: Date())
        try GoalStore.save([goal], homeDirectory: home)

        var requestedTitle = ""
        let subtasks = await OrchestratorGoalPlanService.ensureSubplan(
            goalID: goal.id, itemTitle: "Инспекция", goalTitle: "Сканер",
            language: .russian, homeDirectory: home,
            planner: { title, _ in
                requestedTitle = title
                return [UserGoal.PlanItem(title: "Прочитать web.rs", status: .todo, note: nil)]
            })
        #expect(requestedTitle.contains("Инспекция"))
        #expect(subtasks?.map(\.title) == ["Прочитать web.rs"])
        let reloaded = GoalStore.load(homeDirectory: home).first
        #expect(reloaded?.plan.first?.subtasks.map(\.title) == ["Прочитать web.rs"])
    }

    @Test("ensureSubplan не перезаписывает существующие подшаги и не зовёт планер")
    func ensureSubplanSkipsExisting() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = UserGoal(id: UUID(), title: "Сканер",
                            plan: [item("Инспекция", subtasks: [item("Готовый подшаг")])],
                            state: .active, createdAt: Date(), updatedAt: Date())
        try GoalStore.save([goal], homeDirectory: home)

        var plannerCalled = false
        let subtasks = await OrchestratorGoalPlanService.ensureSubplan(
            goalID: goal.id, itemTitle: "Инспекция", goalTitle: "Сканер",
            language: .russian, homeDirectory: home,
            planner: { _, _ in plannerCalled = true; return [item("Новый")] })
        #expect(!plannerCalled)
        #expect(subtasks?.map(\.title) == ["Готовый подшаг"])
    }

    @Test("ensureSubplan при пустой декомпозиции ничего не пишет")
    func ensureSubplanEmptyPlannerNoWrite() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = UserGoal(id: UUID(), title: "Сканер",
                            plan: [item("Инспекция")], state: .active,
                            createdAt: Date(), updatedAt: Date())
        try GoalStore.save([goal], homeDirectory: home)

        let subtasks = await OrchestratorGoalPlanService.ensureSubplan(
            goalID: goal.id, itemTitle: "Инспекция", goalTitle: "Сканер",
            language: .russian, homeDirectory: home,
            planner: { _, _ in [] })
        #expect(subtasks == nil)
        #expect(GoalStore.load(homeDirectory: home).first?.plan.first?.subtasks.isEmpty == true)
    }
}
