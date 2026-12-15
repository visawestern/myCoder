import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// «Старт» цели должен запускать автономный цикл: отправить промпт цели в
/// чат как юзер (с полным контекстом), контролировать, помечать прогресс и
/// продолжать, пока цель не выполнена (директива 2026-11-09).
@MainActor
@Suite("ЦЕЛЬ — запуск и авто-цикл")
struct GoalRunnerLogicTests {

    private func goal(plan: [UserGoal.PlanItem]) -> UserGoal {
        UserGoal(title: "Цель", plan: plan)
    }

    private func item(_ title: String, _ status: UserGoal.PlanItem.Status) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: status)
    }

    // MARK: - Первое сообщение

    @Test("Промпт старта — полный промпт цели (цель+план+продолжение, без адвоката)")
    func launchMessageIsFullPrompt() {
        let g = goal(plan: [item("Шаг 1", .todo)])
        let message = GoalRunner.launchMessage(goal: g, language: .russian)
        #expect(message.contains(g.title))
        #expect(message.contains("Шаг 1"))
        #expect(message.contains("Продолжай по плану") || message.contains("summary"))  // полнота
        // Инструкция адвоката дьявола — для внутренней проверки, не для хода:
        // раньше она дублировала план и уводила модель в JSON-вердикт.
        #expect(!message.contains(GoalVerificationPromptBuilder.devilAdvocateSystem(language: .russian)))
        #expect(message.components(separatedBy: "Шаг 1").count == 2, "шаг ровно один раз")
    }

    // MARK: - Обновление плана по вердикту

    @Test("Вердикт complete → все шаги done")
    func completeVerdictMarksAllDone() {
        let plan = [item("Шаг 1", .todo), item("Шаг 2", .inProgress)]
        let updated = GoalRunner.updatedPlan(plan, verdict: GoalVerdict(complete: true, notDone: [], reason: "", valid: true))
        #expect(updated.allSatisfy { $0.status == .done })
    }

    @Test("Неполный вердикт → подтверждённые шаги done, остальные in_progress")
    func incompleteVerdictMarksProgress() {
        let plan = [item("Шаг 1", .todo), item("Шаг 2", .todo), item("Шаг 3", .done)]
        let verdict = GoalVerdict(complete: false, notDone: ["Шаг 2"], reason: "Шаг 2 не готов", valid: true)
        let updated = GoalRunner.updatedPlan(plan, verdict: verdict)
        let byTitle = Dictionary(uniqueKeysWithValues: updated.map { ($0.title, $0.status) })
        #expect(byTitle["Шаг 1"] == .done)      // не в notDone → подтверждён
        #expect(byTitle["Шаг 2"] == .inProgress) // текущая работа
        #expect(byTitle["Шаг 3"] == .done)
    }

    @Test("Пустой notDone при неполном вердикте → ничего не портит")
    func emptyNotDoneDoesNotBreakPlan() {
        let plan = [item("Шаг 1", .todo)]
        let updated = GoalRunner.updatedPlan(plan, verdict: GoalVerdict(complete: false, notDone: [], reason: "", valid: true))
        #expect(updated.count == 1)
        #expect(updated[0].status == .done) // пустой notDone → считаем всё выполненным
    }

    @Test("Сложные статусы: blocked не трогается, если в notDone")
    func blockedStaysBlockedWhenInNotDone() {
        let plan = [item("Шаг 1", .blocked)]
        let updated = GoalRunner.updatedPlan(plan, verdict: GoalVerdict(complete: false, notDone: ["Шаг 1"], reason: "", valid: true))
        #expect(updated[0].status == .blocked)
    }

    @Test("blocked вне notDone остаётся blocked, а не становится done")
    func blockedNotInNotDoneStaysBlocked() {
        // Контракт updatedPlan: blocked — это не «готово»; модель могла
        // забыть перечислить шаг в notDone, и он не должен молча закрыться.
        let plan = [item("Шаг 1", .blocked), item("Шаг 2", .todo)]
        let updated = GoalRunner.updatedPlan(plan, verdict: GoalVerdict(complete: false, notDone: ["Шаг 2"], reason: "Шаг 2 не готов", valid: true))
        let byTitle = Dictionary(uniqueKeysWithValues: updated.map { ($0.title, $0.status) })
        #expect(byTitle["Шаг 1"] == .blocked)
        #expect(byTitle["Шаг 2"] == .inProgress)
    }

    // MARK: - Продолжение цикла

    @Test("continue неполном вердикте цикл продолжается, при complete — завершается")
    func shouldContinueFollowsVerdict() {
        #expect(GoalRunner.shouldContinue(after: GoalVerdict(complete: false, notDone: ["x"], reason: "", valid: true)))
        #expect(!GoalRunner.shouldContinue(after: GoalVerdict(complete: true, notDone: [], reason: "", valid: true)))
    }

    @Test("Запуск цели сразу помечает её активной")
    func launchMarksGoalActive() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = UserGoal(title: "Запустить", chatID: "chat-a")
        try GoalStore.upsert(goal, homeDirectory: home)
        let launched = GoalLauncher.launch(
            goalID: goal.id,
            homeDirectory: home,
            language: .russian,
            fallbackChatID: "chat-a"
        )
        #expect(launched)
        #expect(GoalStore.load(homeDirectory: home).first?.state == .active)
    }

    @Test("Запуск проектной цели привязывает её к чату и она больше не прыгает")
    func launchBindsProjectGoalToFallbackChat() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        // A goal created without a chat (project scope / legacy).
        let goal = UserGoal(title: "Проектная", projectPath: "/p")
        try GoalStore.upsert(goal, homeDirectory: home)

        #expect(GoalLauncher.launch(
            goalID: goal.id,
            homeDirectory: home,
            language: .russian,
            fallbackChatID: "chat-a"
        ))

        let stored = try #require(GoalStore.load(homeDirectory: home).first)
        #expect(stored.chatID == "chat-a")
        #expect(stored.projectPath == "/p")
        #expect(stored.state == .active)
        // It is now visible in chat-a and invisible in chat-b.
        #expect(GoalContextLogic.matches(
            stored, context: GoalContext(chatID: "chat-a", projectPath: "/p")
        ))
        #expect(!GoalContextLogic.matches(
            stored, context: GoalContext(chatID: "chat-b", projectPath: "/p")
        ))
    }

    @Test("Запуск уже привязанной цели не перепривязывает её к другому чату")
    func launchNeverRebindsAnExistingChatGoal() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let goal = UserGoal(title: "Своя", projectPath: "/p", chatID: "chat-a")
        try GoalStore.upsert(goal, homeDirectory: home)

        _ = GoalLauncher.launch(
            goalID: goal.id,
            homeDirectory: home,
            language: .russian,
            fallbackChatID: "chat-b"
        )

        #expect(GoalStore.load(homeDirectory: home).first?.chatID == "chat-a")
    }

    @Test("Панельный путь: create в контексте текущего чата привязывает цель к нему")
    func panelCreateBindsCurrentChat() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        // Контекст открытого чата N3 — как его собирает GoalsSection.
        let context = GoalContext(chatID: "chat-n3", projectPath: "/proj")
        let outcome = try GoalService.apply(
            .create(title: "доделай план"), homeDirectory: home,
            language: .russian, context: context)
        let goalID = try #require(outcome.createdGoalID)
        #expect(GoalLauncher.launch(
            goalID: goalID, homeDirectory: home,
            language: .russian, fallbackChatID: context.chatID))

        let stored = try #require(GoalStore.load(homeDirectory: home).first)
        #expect(stored.chatID == "chat-n3")
        #expect(stored.state == .active)
        #expect(GoalContextLogic.matches(stored, context: context))
    }
}
