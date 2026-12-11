import Foundation
import Combine

/// In-memory view over persisted `ExpectedTask` rows, one list per chat.
/// Every mutation writes through to the program database, so a relaunch
/// restores the queue instead of losing directives.
@MainActor
final class ExpectedTaskStore: ObservableObject {
    static let shared = ExpectedTaskStore()

    @Published private(set) var tasksBySessionID: [String: [ExpectedTask]] = [:]

    private let bridge: DatabaseBridge

    /// - Input: the database bridge (tests inject an in-memory one);
    ///   `markInterrupted` clears the in-flight statuses left by a crash.
    init(bridge: DatabaseBridge = .shared, markInterrupted: Bool = true) {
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
    func load(sessionID: String) {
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
    func add(_ task: ExpectedTask) {
        bridge.insertExpectedTask(task)
        tasksBySessionID[task.sessionID, default: []].append(task)
    }

    /// Mutate one task in place (status, reason, child ids…) and persist it.
/// - Input: id, sessionID, body
/// - Output: none
/// - What: mutates one task and persists it
/// - Dependencies: DatabaseBridge.updateExpectedTask
    func update(id: UUID, sessionID: String, _ body: (inout ExpectedTask) -> Void) {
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
    func cancel(id: UUID, sessionID: String) {
        update(id: id, sessionID: sessionID) { task in
            _ = ExpectedTaskStatusLogic.transition(&task, to: .cancelled)
        }
    }

/// - Input: sessionID
/// - Output: cached tasks
/// - What: one chat's list
/// - Dependencies: tasksBySessionID
    func tasks(for sessionID: String) -> [ExpectedTask] {
        tasksBySessionID[sessionID] ?? []
    }

    /// One task by id, across the loaded chats.
/// - Input: id
/// - Output: task or nil
/// - What: searches all loaded chats
/// - Dependencies: tasksBySessionID
    func task(id: UUID) -> ExpectedTask? {
        tasksBySessionID.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    /// Tasks that are not finished, across every loaded chat. The commit gate
    /// reads this.
/// - Input: none
/// - Output: non-terminal tasks
/// - What: flattens and filters every loaded chat
/// - Dependencies: isTerminal
    func allActiveTasks() -> [ExpectedTask] {
        tasksBySessionID.values.flatMap { $0 }.filter { !$0.isTerminal }
    }
}
