import Foundation

import MyCoderCore
import MyCoderStorage
extension MyCoderAPIServer {

    /// - Input: `query` — `since=<seq>&wait=<seconds>` (wait клампится к 0...25).
    /// - Output: HTTP 200 JSON `{events, nextSeq, pendingApprovals, pendingQuestion, activeGoal}`.
    /// - What: событийный канал приложения (long-poll): события шины
    ///   `AppEventBus` после `since`; при `wait>0` запрос висит до следующего
    ///   события или таймаута. Pending-снапшот на момент ответа даёт клиенту
    ///   контекст для решений без отдельного запроса состояния.
    /// - Dependencies: `AppEventBus`, `ToolApprovalCenter`, `GoalStore`, `jsonResponse`.
    package func handleEvents(query: String) async -> String {
        var since: Int64 = 0
        var wait: TimeInterval = 0
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let value = String(parts[1])
            switch String(parts[0]) {
            case "since": since = Int64(value) ?? 0
            case "wait": wait = min(max(Double(value) ?? 0, 0), 25)
            default: break
            }
        }
        guard let appState = await Self.mainRead({ currentAppState() }) else {
            return jsonResponse(["error": "app not ready"])
        }
        let events = await appState.environment.events.events(after: since, waitTimeout: wait)
        let nextSeq = events.last?.seq ?? since
        let pending = await Self.mainRead { () -> [String: Any] in
            let approvals = appState.environment.approvals.allPendingApprovals().map { entry in
                AppEventPayloads.approvalPayload(
                    entry.approval, sessionID: entry.sessionID, assistantID: entry.assistantID)
            }
            let question: Any = currentAppState()?.pendingQuestionRequest
                .map(AppEventPayloads.questionPayload) ?? NSNull()
            let goals = GoalStore.load(
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            let scoped = currentAppState().map { state in
                GoalContextLogic.visibleGoals(goals, context: GoalContextLogic.context(
                    chatID: state.selectedSession?.id,
                    sessionDirectory: state.selectedSession?.directory,
                    selectedWorkspacePath: state.selectedWorkspace?.path))
            } ?? goals
            let activeGoal: Any = scoped.first { $0.state == .active }
                .map(AppEventPayloads.goalSummary) ?? NSNull()
            return [
                "pendingApprovals": approvals,
                "pendingQuestion": question,
                "activeGoal": activeGoal
            ]
        }
        var payload = pending
        payload["events"] = events.map(\.dictionary)
        payload["nextSeq"] = nextSeq
        return jsonResponse(payload)
    }
}
