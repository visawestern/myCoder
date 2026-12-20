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
        let pending = await Self.mainRead { () -> [String: Any]? in
            // The owner can change while long-polling. Never mix its pending
            // state with buffered events from a window that is no longer current.
            guard currentAppState() === appState else { return nil }
            let approvals = appState.environment.approvals.allPendingApprovals().map { entry in
                AppEventPayloads.approvalPayload(
                    entry.approval, sessionID: entry.sessionID, assistantID: entry.assistantID)
            }
            let question: Any = appState.pendingQuestionRequest
                .map(AppEventPayloads.questionPayload) ?? NSNull()
            let goals = GoalStore.load(homeDirectory: appState.registryHomeDirectory)
            let context = GoalContextLogic.context(
                chatID: appState.selectedSession?.id,
                sessionDirectory: appState.selectedSession?.directory,
                selectedWorkspacePath: appState.selectedWorkspace?.path)
            let scoped = GoalContextLogic.visibleGoals(goals, context: context)
            let activeGoal: Any = scoped.first { $0.state == .active }
                .map(AppEventPayloads.goalSummary) ?? NSNull()
            return [
                "pendingApprovals": approvals,
                "pendingQuestion": question,
                "activeGoal": activeGoal
            ]
        }
        guard var payload = pending else {
            return jsonResponse(["error": "app not ready"])
        }
        payload["events"] = events.map(\.dictionary)
        payload["nextSeq"] = nextSeq
        return jsonResponse(payload)
    }
}
