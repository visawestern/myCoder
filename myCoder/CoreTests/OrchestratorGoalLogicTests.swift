import Foundation
import Testing
@testable import MyCoderCore

/// Оркестратор сам ставит цель для внешней модели (директива 2026-12-05),
/// но явная цель пользователя всегда важнее автоматической.
@Suite("Orchestrator goal — auto-create and plan parsing")
struct OrchestratorGoalLogicTests {

    @Test("Авто-цель — только по явному запросу цели (owner report 2026-12-07)")
    func autoCreateConditions() {
        // Обычное задание НЕ создаёт цель само: пользователь её не задавал,
        // а цикл продолжений по самодельному плану не обязан запускаться.
        #expect(!OrchestratorGoalLogic.shouldAutoCreate(
            mode: .orchestrator, hasActiveGoal: false, request: "Почини сабмит"))
        #expect(!OrchestratorGoalLogic.shouldAutoCreate(
            mode: .orchestrator, hasActiveGoal: false,
            request: "Выполни шаги:\n1) git status\n2) git checkout main"))
        // Явный запрос цели — создаёт (только в оркестраторе, без активной).
        #expect(OrchestratorGoalLogic.shouldAutoCreate(
            mode: .orchestrator, hasActiveGoal: false,
            request: "Поставь цель: почини сабмит и докажи тестами"))
        #expect(OrchestratorGoalLogic.shouldAutoCreate(
            mode: .orchestrator, hasActiveGoal: false,
            request: "Создай цель — пройти все тесты"))
        #expect(OrchestratorGoalLogic.shouldAutoCreate(
            mode: .orchestrator, hasActiveGoal: false,
            request: "/goal почистить проект"))
        #expect(!OrchestratorGoalLogic.shouldAutoCreate(
            mode: .orchestrator, hasActiveGoal: true,
            request: "Поставь цель: ещё одна"))
        #expect(!OrchestratorGoalLogic.shouldAutoCreate(
            mode: .pointContext, hasActiveGoal: false,
            request: "Поставь цель: почини сабмит"))
        #expect(!OrchestratorGoalLogic.shouldAutoCreate(
            mode: .normal, hasActiveGoal: false,
            request: "Поставь цель: почини сабмит"))
        #expect(!OrchestratorGoalLogic.shouldAutoCreate(
            mode: .orchestrator, hasActiveGoal: false, request: "  \n "))
    }

    @Test("Пустой план активной цели лечится только в оркестраторе")
    func healEmptyPlanDecision() {
        #expect(OrchestratorGoalLogic.shouldHealPlan(
            mode: .orchestrator, hasActiveGoal: true,
            activePlanIsEmpty: true, request: "Проверь проект"))
        #expect(!OrchestratorGoalLogic.shouldHealPlan(
            mode: .orchestrator, hasActiveGoal: true,
            activePlanIsEmpty: false, request: "Проверь проект"))
        #expect(!OrchestratorGoalLogic.shouldHealPlan(
            mode: .pointContext, hasActiveGoal: true,
            activePlanIsEmpty: true, request: "Проверь проект"))
        #expect(!OrchestratorGoalLogic.shouldHealPlan(
            mode: .orchestrator, hasActiveGoal: false,
            activePlanIsEmpty: true, request: "Проверь проект"))
        #expect(!OrchestratorGoalLogic.shouldHealPlan(
            mode: .orchestrator, hasActiveGoal: true,
            activePlanIsEmpty: true, request: "  \n "))
    }

    @Test("Заголовок из запроса схлопывает пробелы и режется до 120 символов")
    func titleIsCollapsedAndTrimmed() {
        #expect(OrchestratorGoalLogic.title(for: "почини\n  сабмит   курса") == "почини сабмит курса")
        let long = String(repeating: "a", count: 300)
        let title = OrchestratorGoalLogic.title(for: long)
        #expect(title.count == 120)
        #expect(title.hasSuffix("…"))
    }

    @Test("Шаги парсятся из грязного ответа модели")
    func stepsParsedFromMessyAnswer() {
        let answer = """
        Вот план: {"steps": ["  Изучить submit ", "", 42, "Исправить",
        "Прогнать тесты"]} — начни с первого.
        """
        #expect(OrchestratorGoalLogic.parseSteps(from: answer)
            == ["Изучить submit", "Исправить", "Прогнать тесты"])
    }

    @Test("Мусор вместо JSON даёт пустой список, а не выдуманные шаги")
    func junkYieldsNoSteps() {
        #expect(OrchestratorGoalLogic.parseSteps(from: "просто текст").isEmpty)
        #expect(OrchestratorGoalLogic.parseSteps(from: "{\"steps\": 7}").isEmpty)
    }

    @Test("План ограничен 12 шагами")
    func planIsCapped() {
        let steps = (1...20).map { "шаг \($0)" }
        let json = "{\"steps\":[\(steps.map { "\"\($0)\"" }.joined(separator: ","))]}"
        #expect(OrchestratorGoalLogic.parseSteps(from: json).count == 12)
    }

    @Test("Пустой парс превращается в честный план из самой задачи")
    func fallbackPlanFromPrompt() {
        let plan = OrchestratorGoalLogic.plan(from: [], fallbackRequest: "Почини сабмит")
        #expect(plan.count == 1)
        #expect(plan.first?.title == "Почини сабмит")
        #expect(plan.first?.status == .todo)
    }

    @Test("Шаги становятся пунктами todo в исходном порядке")
    func stepsBecomeTodoItems() {
        let plan = OrchestratorGoalLogic.plan(from: ["A", "B"], fallbackRequest: "unused")
        #expect(plan.map(\.title) == ["A", "B"])
        #expect(plan.allSatisfy { $0.status == .todo && $0.note == nil })
    }
}
