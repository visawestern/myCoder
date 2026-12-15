import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// The user must see the FULL prompt of a goal — the goal itself, its plan,
/// the continuation instruction and the devil's-advocate verification prompt —
/// both in the composer spoiler and in the right sidebar. A prompt longer
/// than ten wrapped lines must scroll instead of pushing the panel away.
@MainActor
@Suite("Полный промпт цели")
struct GoalPromptTests {

    private func goal(plan: [UserGoal.PlanItem] = []) -> UserGoal {
        UserGoal(title: "Переработать отчёт по продажам", plan: plan, state: .active)
    }

    @Test("Промпт содержит цель, план и продолжение — ровно по разу")
    func promptContainsEveryPart() {
        let plan = [
            UserGoal.PlanItem(title: "Собрать требования", status: .done),
            UserGoal.PlanItem(title: "Сгенерировать отчёт", status: .inProgress)
        ]
        let prompt = GoalPromptBuilder.fullPrompt(goal: goal(plan: plan), language: .russian)

        #expect(prompt.contains("Переработать отчёт по продажам"), "цель должна быть в промпте")
        #expect(prompt.contains("Собрать требования"))
        #expect(prompt.contains("Сгенерировать отчёт"))
        #expect(prompt.contains("[done]"), "статус шага должен быть виден")
        #expect(prompt.contains("[in_progress]"))
        #expect(prompt.contains(GoalVerificationPromptBuilder.continuationMessage(language: .russian)),
                "инструкция продолжения должна быть в промпте")
        // Дефект 2026-12-07: план печатался дважды (шапка + verificationUser),
        // а системный промпт адвоката дьявола попадал в сообщение модели.
        #expect(prompt.components(separatedBy: "Собрать требования").count == 2,
                "каждый шаг плана — ровно один раз")
        #expect(prompt.components(separatedBy: "Переработать отчёт по продажам").count == 2,
                "цель — ровно один раз")
        #expect(!prompt.contains(GoalVerificationPromptBuilder.devilAdvocateSystem(language: .russian)),
                "инструкция адвоката дьявола — для внутренней модели, не для хода")
    }

    @Test("Промпт детерминирован — два вызова совпадают")
    func promptIsDeterministic() {
        let first = GoalPromptBuilder.fullPrompt(goal: goal(), language: .russian)
        let second = GoalPromptBuilder.fullPrompt(goal: goal(), language: .russian)
        #expect(first == second)
    }

    @Test("Цель без плана: промпт требует сначала составить план")
    func emptyPlanIsStated() {
        let prompt = GoalPromptBuilder.fullPrompt(goal: goal(), language: .russian)
        #expect(prompt.contains("Переработать отчёт по продажам"))
        #expect(prompt.contains("план пуст"), "пустой план должен быть назван прямо")
        #expect(prompt.contains("Сначала составь план"),
                "фактически: пустой план не просит построить план — модель начинает искать заново")
        #expect(!prompt.contains("План ещё не полностью готов"),
                "для пустого плана нельзя говорить «продолжай по плану»")
    }

    /// Живой дефект 2026-12-06: в полном промпте всегда стоял
    /// «Последний ответ модели: (пусто)», хотя последний ответ в чате
    /// был непустым — отображение обязано показывать реальный ответ.
    @Test("Последний ответ модели подставляется в промпт, а не пустота")
    func lastAssistantAnswerFilled() {
        let prompt = GoalPromptBuilder.fullPrompt(
            goal: goal(), lastAssistantText: "Париж — столица Франции.", language: .russian)
        #expect(prompt.contains("Париж — столица Франции."))
        #expect(!prompt.contains("(пусто)"))
        // Без ответа (старт цели) секции нет вовсе — никакой «(пусто)».
        let launched = GoalPromptBuilder.fullPrompt(goal: goal(), language: .russian)
        #expect(!launched.contains("(пусто)"))
        #expect(!launched.contains("Последний ответ модели"))
    }

    @Test("Непустой план использует обычное продолжение")
    func nonEmptyPlanUsesContinuation() {
        let plan = [UserGoal.PlanItem(title: "Шаг 1", status: .inProgress)]
        let prompt = GoalPromptBuilder.fullPrompt(goal: goal(plan: plan), language: .russian)
        #expect(prompt.contains(GoalVerificationPromptBuilder.continuationMessage(language: .russian)))
        #expect(!prompt.contains("Сначала составь план"))
    }

    @Test("Английская версия промпта тоже собирается")
    func englishPrompt() {
        let prompt = GoalPromptBuilder.fullPrompt(goal: goal(), language: .english)
        #expect(prompt.contains("Goal:"), "английский промпт должен быть на английском")
        #expect(prompt.contains("Переработать отчёт по продажам"))
    }

    @Test("Промпт длиннее десяти строк — прокручиваемый")
    func longPromptScrolls() {
        let plan = (1...12).map {
            UserGoal.PlanItem(title: "Шаг \($0)", status: .todo)
        }
        let presentation = GoalPromptPresentation(
            text: GoalPromptBuilder.fullPrompt(goal: goal(plan: plan), language: .russian))
        #expect(presentation.lineCount > 10, "промпт должен быть длиннее десяти строк")
        #expect(presentation.exceedsVisibleLines == true)
    }

    @Test("Порог в десять строк: короткий текст не прокручивается")
    func shortTextDoesNotScroll() {
        let presentation = GoalPromptPresentation(text: "Цель: X\nПлан:\n- шаг")
        #expect(presentation.lineCount == 3)
        #expect(presentation.exceedsVisibleLines == false)
    }

    @Test("Полный промпт цели длиннее десяти строк — он прокручивается")
    func fullPromptAlwaysScrolls() {
        // Realistic goal (9 plan steps like the xspider goal): the prompt is
        // taller than the visible window by depth of plan, not by duplicated
        // blocks — it must scroll instead of pushing the panel away.
        let plan = (1...9).map {
            UserGoal.PlanItem(title: "Шаг \($0)", status: .todo)
        }
        let presentation = GoalPromptPresentation(
            text: GoalPromptBuilder.fullPrompt(goal: goal(plan: plan), language: .russian))
        #expect(presentation.lineCount > GoalPromptPresentation.visibleLineLimit)
        #expect(presentation.exceedsVisibleLines == true)
    }

    @Test("Видимых строк — ровно десять")
    func visibleLineLimitIsTen() {
        #expect(GoalPromptPresentation.visibleLineLimit == 10)
    }
}
