import Foundation

import MyCoderCore
import MyCoderStorage
/// Записывает todo-чеклист в план видимой цели (ЦЕЛЬ).
///
/// Вызывается сразу после исполнения todo-инструмента: чеклист — единый
/// источник правды, а `goal.plan` должен пережить перезапуск приложения.
/// Цель выбирается по контексту чата/проекта теми же правилами, что и
/// панель: активная, иначе самая новая незавершённая.
package enum GoalPlanSyncService {

    /// Синхронизирует план цели с todo-элементами.
    ///
    /// Вход: `todoItems` — сохранённый чеклист; `context` — чат/проект;
    /// `homeDirectory` — где лежит `goals.json`; `fileManager` — для тестов.
    /// Выход: true, если план цели реально изменился.
    /// Зависимости: `GoalStore`, `GoalContextLogic`, `GoalPlanSyncLogic`,
    /// уведомление `myCoderGoalStoreChanged` для панели.
    @discardableResult
    /// - Input: `todoItems` — [[String: Any]], `context` — GoalContext, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Синхронизирует план цели с todo-элементами.
    /// - Dependencies: `GoalContext`, `FileManager.default`, `FileManager`, `GoalPlanSyncLogic.planItems`
    package static func sync(todoItems: [[String: Any]],
                     context: GoalContext,
                     homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                     fileManager: FileManager = .default) -> Bool {
        let plan = GoalPlanSyncLogic.planItems(fromTodoItems: todoItems)
        return apply(plan, context: context, homeDirectory: homeDirectory, fileManager: fileManager)
    }

    /// Синхронизирует план цели с уже собранными шагами панели.
    ///
    /// Вход: `steps` — шаги правой панели; `context`, `homeDirectory`,
    /// `fileManager` — как у `sync(todoItems:…)`.
    /// Выход: true, если план цели реально изменился.
    /// Зависимости: `GoalStore`, `GoalContextLogic`, `GoalPlanSyncLogic`.
    @discardableResult
    /// - Input: `steps` — [TaskStep], `context` — GoalContext, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Синхронизирует план цели с уже собранными шагами панели.
    /// - Dependencies: `TaskStep`, `GoalContext`, `FileManager.default`, `FileManager`, `GoalPlanSyncLogic.planItems`
    package static func sync(steps: [TaskStep],
                     context: GoalContext,
                     homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                     fileManager: FileManager = .default) -> Bool {
        let plan = GoalPlanSyncLogic.planItems(fromSteps: steps)
        return apply(plan, context: context, homeDirectory: homeDirectory, fileManager: fileManager)
    }

    /// Записывает готовый план в видимую цель, если он отличается.
    ///
    /// Вход: `plan` — шаги плана; `context` — область видимости цели.
    /// Выход: true только при реальном изменении (пустой план и отсутствие
    /// цели ничего не меняют).
    /// Зависимости: `GoalStore.load/updatePlan`, `GoalContextLogic`.
    /// - Input: `plan` — [UserGoal.PlanItem], `context` — GoalContext, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: Bool
    /// - What: Записывает готовый план в видимую цель, если он отличается.
    /// - Dependencies: `UserGoal`, `PlanItem`, `GoalContext`, `FileManager`, `GoalStore.load`, `GoalContextLogic.visibleGoals`
    private static func apply(_ plan: [UserGoal.PlanItem],
                              context: GoalContext,
                              homeDirectory: URL,
                              fileManager: FileManager) -> Bool {
        guard !plan.isEmpty else { return false }
        let goals = GoalStore.load(homeDirectory: homeDirectory, fileManager: fileManager)
        let visible = GoalContextLogic.visibleGoals(goals, context: context)
        guard let goal = visible.first(where: { $0.state == .active })
            ?? visible.first(where: { $0.state != .done }) else { return false }
        // С подшагами плоская замена уничтожила бы иерархию: мержим статусы
        // по названиям в существующий план (2026-12-07).
        let merged = GoalPlanSyncLogic.merged(existing: goal.plan, synced: plan)
        guard merged != goal.plan else { return false }
        guard (try? GoalStore.updatePlan(
            id: goal.id,
            plan: merged,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )) == true else { return false }
        NotificationCenter.default.post(name: .init("myCoderGoalStoreChanged"), object: nil)
        return true
    }

    /// План из чеклиста цели (проектный или per-session) без шагов.
    ///
    /// Вход: `goal` — цель; `homeDirectory` — домашняя папка.
    /// Выход: шаги плана; пусто, если файла нет/он повреждён или у цели уже
    /// есть план.
    /// Зависимости: `ProjectTodoStore`,
    /// `GoalPlanSyncLogic`.
    ///
    /// Нужен для целей, созданных ДО синхронизации: чеклист уже лежит на
    /// диске, но `goal.plan` пуст (жалоба владельца 2026-11-13). Для
    /// standalone-целей читается только свой per-session чеклист:
    /// общий `~/.mycoder/todos.json` не является чеклистом этого чата
    /// (баг 2026-12-07 — цель получала аквариумную очередь).
    /// - Input: `goal` — UserGoal, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: [UserGoal.PlanItem]
    /// - What: План из чеклиста цели (проектный или per-session) без шагов.
    /// - Dependencies: `UserGoal`, `FileManager`, `PlanItem`, `GoalPlanSyncLogic.planItems`
    package static func recoveredPlan(for goal: UserGoal,
                              homeDirectory: URL,
                              fileManager: FileManager = .default) -> [UserGoal.PlanItem] {
        guard goal.plan.isEmpty else { return goal.plan }
        // Источник чеклиста: цель, привязанная к чату, берёт ТОЛЬКО свой
        // per-session чеклист — проектный общий todos.json принадлежит всем
        // чатам проекта, и чат-цель получала чужой план (owner 2026-12-08:
        // цель в N3 показывала 12 пунктов N1 вместо своих 9). Проектный
        // файл читается лишь для непривязанных проектных целей.
        // Общий `~/.mycoder/todos.json` НЕ читается: он legacy, и после
        // разделения хранит чужой чеклист (баг: цель из standalone-чата
        // получала аквариумную очередь).
        let items = storedTodoItems(
            for: goal, homeDirectory: homeDirectory, fileManager: fileManager)
        return GoalPlanSyncLogic.planItems(fromTodoItems: items)
    }

    /// Сырые todo-элементы, относящиеся к цели.
    ///
    /// - Input: `goal`; домашний каталог; менеджер файлов.
    /// - Output: массив элементов (array или `{"todos": [...]}`); пусто,
    ///   если источник не определён или файл отсутствует/повреждён.
    /// - What: для чат-цели — только её per-session файл; для непривязанной
    ///   проектной — проектный; общий legacy-файл не читается.
    /// - Dependencies: `MyCoderPaths`.
    package static func storedTodoItems(for goal: UserGoal, homeDirectory _: URL,
                                fileManager _: FileManager = .default) -> [[String: Any]] {
        if let chatID = goal.chatID, !chatID.isEmpty {
            // Чат-цель читает только свой session-namespace; общий проектный
            // чеклист не подмешивается (класс бага «аквариумной очереди»).
            return ProjectTodoStore.loadItems(
                projectPath: goal.projectPath ?? "",
                sessionID: chatID,
                isProjectless: true
            )
        }
        if let projectPath = goal.projectPath, !projectPath.isEmpty {
            return ProjectTodoStore.loadItems(
                projectPath: projectPath,
                sessionID: nil,
                isProjectless: false
            )
        }
        return []
    }

    /// Проецирует план цели в шаги панели чата.
    ///
    /// - Input: `goal` (план и chatID); `homeDirectory`/`fileManager` не
    ///   используются, оставлены для единой сигнатуры вызовов.
    /// - Output: шаги правой панели; пусто, если цель без чата или плана.
    /// - What: НЕ пишет `todos.json`: у проектного чата этот файл общий на
    ///   весь проект, и план одной цели чата N3 попал бы в чеклист чата N1
    ///   (класс бага «аквариумной очереди» 2026-12-08). Панель чата
    ///   обновляется через `appState.setSteps` (переживает перезапуск в БД).
    /// - Dependencies: `GoalPlanSyncLogic.steps`.
    package static func projectToChat(goal: UserGoal, homeDirectory _: URL,
                              fileManager _: FileManager = .default) -> [TaskStep] {
        guard !goal.plan.isEmpty,
              let chatID = goal.chatID, !chatID.isEmpty else { return [] }
        return GoalPlanSyncLogic.steps(from: goal.plan)
    }

    /// Восстанавливает пустой план цели из `todos.json` и сохраняет его.
    ///
    /// Вход: `goal` — видимая цель; `homeDirectory`.
    /// Выход: актуальный план (восстановленный или исходный).
    /// Зависимости: `recoveredPlan`, `GoalStore.updatePlan`.
    /// - Input: `goal` — UserGoal, `homeDirectory` — URL, `fileManager` — FileManager
    /// - Output: [UserGoal.PlanItem]
    /// - What: Восстанавливает пустой план цели из `todos.json` и сохраняет его.
    /// - Dependencies: `UserGoal`, `FileManager`, `PlanItem`, `GoalStore.updatePlan`
    package static func healPlanIfNeeded(for goal: UserGoal,
                                 homeDirectory: URL,
                                 fileManager: FileManager = .default) -> [UserGoal.PlanItem] {
        let recovered = recoveredPlan(
            for: goal,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )
        guard !recovered.isEmpty, recovered != goal.plan else { return recovered }
        _ = try? GoalStore.updatePlan(
            id: goal.id,
            plan: recovered,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )
        return recovered
    }
}
