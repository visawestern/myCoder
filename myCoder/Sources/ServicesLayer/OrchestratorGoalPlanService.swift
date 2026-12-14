import Foundation
import MyCoderCore
import MyCoderStorage

/// Достраивание пустого плана активной цели через внутреннюю модель
/// (owner report 2026-12-06: панель показывала «план пуст» при живой цели —
/// цель была создана до появления планировщика либо декомпозиция тогда не удалась).
///
/// Сервис отделён от вью: декомпозиция инъецируется тестируемым планером,
/// запись идёт через `GoalStore`, владелец файла — вызов `GoalService.notifyChanged` — остаётся у вызывающего.
package enum OrchestratorGoalPlanService {

    /// Планер шагов: заголовок цели и язык → пункты плана.
    package typealias Planner = (String, AppLanguage) async -> [UserGoal.PlanItem]

    /// - Input: `goal` — цель; `language` — язык приложения; `homeDirectory` —
    ///   где лежит `goals.json`; `planner` — декомпозитор (по умолчанию
    ///   `OrchestratorGoalPlanner.planSteps`, инъекция для тестов).
    /// - Output: true, если план был дописан в стор; false — если план у цели
    ///   непустой, декомпозиция пуста или запись не удалась.
    /// - What: непустой план приоритезируется без вызовов модели; пустой план
    ///   заполняется декомпозицией названия — самой задачи пользователя.
    /// - Dependencies: `OrchestratorGoalPlanner`, `GoalStore`.
    @discardableResult
    package static func healEmptyPlan(of goal: UserGoal,
                              language: AppLanguage,
                              homeDirectory: URL,
                              fileManager: FileManager = .default,
                              planner: Planner? = nil) async -> Bool {
        guard goal.plan.isEmpty else { return false }
        let resolve: Planner = planner ?? { title, lang in
            await OrchestratorGoalPlanner.planSteps(request: title, language: lang)
        }
        let plan = await resolve(goal.title, language)
        guard !plan.isEmpty else { return false }
        return (try? GoalStore.updatePlan(
            id: goal.id,
            plan: plan,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )) == true
    }

    /// Запрос декомпозиции одного шага для внутренней модели.
    ///
    /// - Input: названия цели и шага; язык интерфейса.
    /// - Output: текст запроса планеру.
    /// - What: связка «цель + шаг» на языке интерфейса.
    /// - Dependencies: нет.
    package static func subplanRequest(goalTitle: String, itemTitle: String, language: AppLanguage) -> String {
        language == .russian
            ? "Разбей на подшаги выполнения ТОЛЬКО этот шаг плана (не цель целиком):\nШаг: \(itemTitle)\nЦель целиком: \(goalTitle)"
            : "Break ONLY this plan step into execution substeps (not the whole goal):\nStep: \(itemTitle)\nWhole goal: \(goalTitle)"
    }

    /// Заголовок подплана в тексте продолжения хода.
    ///
    /// - Input: название шага; язык интерфейса.
    /// - Output: заголовок секции подплана.
    /// - What: локализованная подпись для текста продолжения модели.
    /// - Dependencies: нет.
    package static func subplanHeading(itemTitle: String, language: AppLanguage) -> String {
        language == .russian
            ? "Подплан шага «\(itemTitle)»:" 
            : "Subplan for step \"\(itemTitle)\":"
    }

    /// Системная строка чата о поставленной оркестратором цели.
    ///
    /// - Input: заголовок цели; число шагов; язык интерфейса.
    /// - Output: текст системного сообщения.
    /// - What: сборка строки здесь, а не во вью, — сервис владеет текстами хода.
    /// - Dependencies: нет.
    package static func goalCreatedNote(title: String, stepCount: Int, language: AppLanguage) -> String {
        language == .russian
            ? "🎯 Оркестратор поставил цель: \(title) (\(stepCount) шаг(ов))"
            : "🎯 Orchestrator set a goal: \(title) (\(stepCount) step(s))"
    }

    /// Ленивый подплан одного пункта плана (owner directive 2026-12-07):
    /// при активации пункта внутренняя модель декомпозирует его в подшаги
    /// выполнения, и они сохраняются внутрь пункта.
    ///
    /// - Input: id цели и название пункта; название цели; язык; домашний
    ///   каталог; планер (по умолчанию `OrchestratorGoalPlanner.planSteps`).
    /// - Output: подшаги пункта (свежие или уже имеющиеся), либо nil —
    ///   пункт не найден, декомпозиция пуста/дублирует название пункта,
    ///   или запись не удалась.
    /// - What: существующие подшаги возвращаются без вызова планера;
    ///   декомпозиция строится из связки «цель + шаг» и фильтруется от
    ///   fallback-заглушки с тем же названием.
    /// - Dependencies: `OrchestratorGoalPlanner`, `GoalStore`.
    @discardableResult
    package static func ensureSubplan(goalID: UUID, itemTitle: String, goalTitle: String,
                              language: AppLanguage, homeDirectory: URL,
                              fileManager: FileManager = .default,
                              planner: Planner? = nil) async -> [UserGoal.PlanItem]? {
        guard var goal = GoalStore.load(homeDirectory: homeDirectory, fileManager: fileManager)
            .first(where: { $0.id == goalID }),
              let index = goal.plan.firstIndex(where: { $0.title == itemTitle }) else {
            return nil
        }
        if !goal.plan[index].subtasks.isEmpty {
            return goal.plan[index].subtasks
        }
        let resolve: Planner = planner ?? { title, lang in
            await OrchestratorGoalPlanner.planSteps(request: title, language: lang)
        }
        let request = subplanRequest(goalTitle: goalTitle, itemTitle: itemTitle, language: language)
        let decomposed = await resolve(request, language)
        let normalizedParent = itemTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let subtasks = decomposed.filter {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != normalizedParent
        }
        guard !subtasks.isEmpty else { return nil }
        goal.plan[index].subtasks = subtasks
        guard (try? GoalStore.updatePlan(
            id: goal.id, plan: goal.plan,
            homeDirectory: homeDirectory, fileManager: fileManager)) == true else {
            return nil
        }
        return subtasks
    }
}
