import Foundation

/// Достраивание пустого плана активной цели через внутреннюю модель
/// (owner report 2026-12-06: панель показывала «план пуст» при живой цели —
/// цель была создана до появления планировщика либо декомпозиция тогда не удалась).
///
/// Сервис отделён от вью: декомпозиция инъецируется тестируемым планером,
/// запись идёт через `GoalStore`, владелец файла — вызов `GoalService.notifyChanged` — остаётся у вызывающего.
enum OrchestratorGoalPlanService {

    /// Планер шагов: заголовок цели и язык → пункты плана.
    typealias Planner = (String, AppLanguage) async -> [UserGoal.PlanItem]

    /// - Input: `goal` — цель; `language` — язык приложения; `homeDirectory` —
    ///   где лежит `goals.json`; `planner` — декомпозитор (по умолчанию
    ///   `OrchestratorGoalPlanner.planSteps`, инъекция для тестов).
    /// - Output: true, если план был дописан в стор; false — если план у цели
    ///   непустой, декомпозиция пуста или запись не удалась.
    /// - What: непустой план приоритезируется без вызовов модели; пустой план
    ///   заполняется декомпозицией названия — самой задачи пользователя.
    /// - Dependencies: `OrchestratorGoalPlanner`, `GoalStore`.
    @discardableResult
    static func healEmptyPlan(of goal: UserGoal,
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
}
