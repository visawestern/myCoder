import SwiftUI

extension ChatPanelView {

    /// Синхронизация панели после тула в текстовом цикле MiMo Serve (U5):
    /// todo_write/task_* пишет todos.json, а панель обновлялась только по
    /// SSE. Единый источник правды — сохранённый чеклист.
    ///
    /// Вход: вызов тула, исполнитель, sessionID.
    /// Выход: нет.
    /// Зависимости: `TodoPanelSyncLogic`, `GoalPlanSyncService`, `appState`.
    @MainActor
    /// - What: после todo-тула перечитывает чеклист и обновляет steps и план цели в панели.
    package func syncTodoAfterTool(
        _ call: WebToolCall,
        executor: ProjectWebToolExecutor,
        sessionID: String
    ) async {
        guard TodoPanelSyncLogic.updatesChecklist(toolName: call.name) else { return }
        let todoItems = executor.loadTodoItems()
        let steps = TodoPanelSyncLogic.steps(fromTodoItems: todoItems)
        self.appState.setSteps(steps, for: sessionID)
        if !steps.isEmpty { self.appState.showGoal = true }
        // ЦЕЛЬ: чеклист модели — это и есть план цели; без записи в
        // goal.plan панель показывает «Нет шагов» (2026-11-13).
        GoalPlanSyncService.sync(
            todoItems: todoItems,
            context: self.appState.goalContext(for: sessionID)
        )
    }
}
