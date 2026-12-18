import Foundation

import MyCoderCore
import MyCoderStorage
/// Mechanical gate in front of commit/push: while a directive that may still
/// change files is in flight, the commit must wait for its results and their
/// verification. This is not a model decision and never auto-approves.
///
/// The gate is consulted by the git tool executor and by the `git.commit` /
/// `git.push` app actions; both receive the active tasks from the
/// `ExpectedTaskStore` (wired when the store exists).
package enum CommitGateLogic {

    /// Statuses that may still produce file changes (F-WT-7): pending может
    /// стартовать в любой момент, queuedInline вот-вот отправится,
    /// interrupted после краша восстановится в работу.
    package static let blockingStatuses: Set<ExpectedTask.Status> = [
        .pending, .queuedInline, .interrupted,
        .assessing, .runningParallel, .verifying, .deferred,
    ]

    /// - Input: one task.
    /// - Output: true while it can still change files.
    /// - What: checks the blocking status set
    /// - Dependencies: blockingStatuses
    package static func mayTouchFiles(_ task: ExpectedTask) -> Bool {
        blockingStatuses.contains(task.status)
    }

    /// - Input: all tasks of a chat (or all chats).
    /// - Output: the ones that block a commit.
    /// - What: filters the tasks that still block
    /// - Dependencies: mayTouchFiles
    package static func blockingTasks(_ tasks: [ExpectedTask]) -> [ExpectedTask] {
        tasks.filter(mayTouchFiles)
    }

    /// - Input: the blocking tasks.
    /// - Output: the tool result shown to the model instead of running git.
    /// - What: English on purpose — it is a tool result for the model, not UI.
    /// - Dependencies: ExpectedTask
    package static func blockedMessage(_ tasks: [ExpectedTask]) -> String {
        let names = tasks.prefix(5).map { "\"\($0.text.prefix(60))\"" }.joined(separator: ", ")
        let extra = tasks.count > 5 ? " and \(tasks.count - 5) more" : ""
        return "⛔ commit/push blocked: parallel work is still in flight: \(names)\(extra). "
            + "Wait for the sub-agent results, verify them, then commit."
    }
}
