import Foundation

import MyCoderCore
import MyCoderServices

/// The "Tool calls" role in the chat tool loop (owner 2026-12-13): turns an
/// announced action or a broken call block into one real call. Only in
/// router mode, only when the role is on and has an OpenAI-compatible model.
/// Запросы ремонта — в `ToolCallRepairService` (книга, п. 3.1); вью даёт
/// только настройки роли и журнал маршрута.
extension ChatPanelView {

    /// - Input: чат, рабочая модель и id хода.
    /// - Output: сервис ремонта вызовов для движка.
    /// - What: цель роли «Tool calls» читается из настроек в момент ремонта,
    ///   узел роли пишется в журнал маршрута приложения.
    /// - Dependencies: `ToolCallRepairService`, `toolCallRoleTarget`,
    ///   `AppState.recordRouteJournalEntry`.
    package func toolCallRepairService(sessionID: String?, model: String, turnID: String) -> ToolCallRepairService {
        let console = appState.environment.console
        return ToolCallRepairService(
            roleTarget: { self.toolCallRoleTarget() },
            journal: { entry in self.appState.recordRouteJournalEntry(entry) },
            context: ToolCallRepairContext(sessionID: sessionID, model: model, turnID: turnID,
                                           stats: appState.environment.toolCallRepairStats,
                                           log: { line in await console.record(sessionID, line) }))
    }

    /// - Input: нет.
    /// - Output: модель роли «Tool calls» или nil (роль выключена, режим не
    ///   по ролям, назначение неполное или не OpenAI-совместимое).
    /// - What: читает текущие настройки маршрутизации.
    /// - Dependencies: `RoleTransportResolver`, `AppState.roleTransportContext`.
    @MainActor
    package func toolCallRoleTarget() -> ToolCallRoleTarget? {
        let config = appState.modelRoutingConfiguration
        guard config.mode == .perRole, config.isRoleEnabled(.toolCall),
              let assignment = config.assignments[.toolCall], assignment.isComplete,
              case .openAICompatible(let baseURL, let apiKey, let model) = RoleTransportResolver.kind(
                for: assignment, context: appState.roleTransportContext()) else { return nil }
        return ToolCallRoleTarget(assignment: assignment, baseURL: baseURL, apiKey: apiKey, model: model)
    }
}
