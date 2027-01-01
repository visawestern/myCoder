import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
/// In-memory view over persisted `ExpectedTask` rows, one list per chat.
/// Every mutation writes through to the program database, so a relaunch
/// restores the queue instead of losing directives.
@MainActor
package final class ExpectedTaskStore: ObservableObject {

    @Published package private(set) var tasksBySessionID: [String: [ExpectedTask]] = [:]

    private let bridge: DatabaseBridge

    /// - Input: the database bridge (tests inject an in-memory one);
    ///   `markInterrupted` clears the in-flight statuses left by a crash.
    package init(bridge: DatabaseBridge = .shared, markInterrupted: Bool = true) {
        self.bridge = bridge
        if markInterrupted {
            bridge.markInFlightExpectedTasksInterrupted()
        }
    }

    /// Load one chat's tasks from the database into the published cache.
    /// - Input: sessionID
    /// - Output: none
    /// - What: replaces the cached list from the database
    /// - Dependencies: DatabaseBridge.expectedTasks
    package func load(sessionID: String) {
        var tasks = bridge.expectedTasks(sessionId: sessionID)
        // Восстановление после краха (F-ET-3): interrupted не имеет пути
        // вперёд сам по себе — ведём его через легальные assessing→deferred,
        // чтобы существующий reevaluate подобрал директиву снова.
        for index in tasks.indices where tasks[index].status == .interrupted {
            if ExpectedTaskStatusLogic.transition(&tasks[index], to: .assessing) {
                _ = ExpectedTaskStatusLogic.transition(&tasks[index], to: .deferred)
                bridge.updateExpectedTask(tasks[index])
            }
        }
        tasksBySessionID[sessionID] = tasks
    }

    /// Persist a new task and show it immediately.
    /// - Input: task
    /// - Output: none
    /// - What: persists then appends to the cache
    /// - Dependencies: DatabaseBridge.insertExpectedTask
    package func add(_ task: ExpectedTask) {
        bridge.insertExpectedTask(task)
        tasksBySessionID[task.sessionID, default: []].append(task)
    }

    /// - Input: active expected-task directive and the preexisting child context.
    /// - Output: read-only research context with search only when exact storage proves the owner.
    /// - What: preserve the generic worker tool contract; never add mutation or an unbound search.
    /// - Dependencies: injected store bridge and narrow ExpectedTaskStrategySearchAuthorization.
    func strategyResearchContext(task: ExpectedTask, context: SubagentRunner.Context) -> SubagentRunner.Context {
        var copy = context
        copy.allowedTools.formIntersection(SubagentRunner.readOnlyTools)
        copy.strategySearchAuthorization = .init(task: task, context: copy, bridge: bridge)
        if copy.strategySearchAuthorization != nil {
            copy.allowedTools.insert(WebEmulatedTool.webSearch.rawValue)
        }
        return copy
    }

    /// Mutate one task in place (status, reason, child ids…) and persist it.
    /// - Input: id, sessionID, body
    /// - Output: none
    /// - What: mutates one task and persists it
    /// - Dependencies: DatabaseBridge.updateExpectedTask
    package func update(id: UUID, sessionID: String, _ body: (inout ExpectedTask) -> Void) {
        guard var tasks = tasksBySessionID[sessionID],
              let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        body(&tasks[index])
        bridge.updateExpectedTask(tasks[index])
        tasksBySessionID[sessionID] = tasks
    }

    /// Convenience for the cancel button.
    /// - Input: id, sessionID
    /// - Output: none
    /// - What: legal transition to cancelled
    /// - Dependencies: ExpectedTaskStatusLogic
    package func cancel(id: UUID, sessionID: String) {
        update(id: id, sessionID: sessionID) { task in
            _ = ExpectedTaskStatusLogic.transition(&task, to: .cancelled)
        }
    }

    /// - Input: sessionID
    /// - Output: cached tasks
    /// - What: one chat's list
    /// - Dependencies: tasksBySessionID
    package func tasks(for sessionID: String) -> [ExpectedTask] {
        tasksBySessionID[sessionID] ?? []
    }

    /// - Input: visible chat and callbacks for work snapshots, inline dispatch, assessment and queue restoration.
    /// - Output: none.
    /// - What: reevaluates ready deferred directives in other chats, then the visible chat's directives.
    /// - Dependencies: `allActiveTasks`, `tasks(for:)`, `OrchestratorIntakeLogic.shouldExecuteNow`.
    package func reevaluateDeferred(
        in sessionID: String,
        snapshot: @MainActor (ExpectedTask) -> ChatWorkSnapshot,
        executeInline: @MainActor (ExpectedTask) -> Void,
        assess: @MainActor (ExpectedTask) -> Void,
        restoreQueue: @MainActor ([ExpectedTask]) -> Void
    ) {
        // A hidden chat can finish a turn too. Do not ask its planner again.
        for task in allActiveTasks() where task.sessionID != sessionID && task.status == .deferred
            && OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: snapshot(task)) {
            executeInline(task)
        }

        guard !sessionID.isEmpty else { return }
        let tasks = tasks(for: sessionID)
        // Keep the crash-recovery fallback for interrupted rows that did
        // not pass through load(sessionID:).
        for task in tasks where task.status == .deferred || task.status == .interrupted {
            if OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: snapshot(task)) {
                executeInline(task)
            } else {
                assess(task)
            }
        }
        restoreQueue(tasks)
    }

    /// One task by id, across the loaded chats.
    /// - Input: id
    /// - Output: task or nil
    /// - What: searches all loaded chats
    /// - Dependencies: tasksBySessionID
    package func task(id: UUID) -> ExpectedTask? {
        tasksBySessionID.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    /// Tasks that are not finished, across every loaded chat. The commit gate
    /// reads this.
    /// - Input: none
    /// - Output: non-terminal tasks
    /// - What: flattens and filters every loaded chat
    /// - Dependencies: isTerminal
    package func allActiveTasks() -> [ExpectedTask] {
        tasksBySessionID.values.flatMap { $0 }.filter { !$0.isTerminal }
    }
}
