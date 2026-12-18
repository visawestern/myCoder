import Foundation

/// Allowed lifecycle transitions of an `ExpectedTask`.
///
/// Terminal statuses never leave themselves: a finished task is history, and
/// a new directive creates a new task. Anything not in the table is refused,
/// so a bug in the dispatcher can never resurrect a dead task.
package enum ExpectedTaskStatusLogic {

    package static let terminal: Set<ExpectedTask.Status> = [.done, .failed, .cancelled]

    /// - Input: any status.
    /// - Output: true for `done`, `failed`, `cancelled`.
    /// - What: checks the terminal set
    /// - Dependencies: terminal
    package static func isTerminal(_ status: ExpectedTask.Status) -> Bool {
        terminal.contains(status)
    }

    /// - Input: current and proposed status.
    /// - Output: true when the move is legal.
    /// - What: explicit table; terminal statuses have no outgoing edges.
    /// - Dependencies: isTerminal
    package static func canTransition(from: ExpectedTask.Status, to: ExpectedTask.Status) -> Bool {
        if isTerminal(from) { return false }
        switch from {
        case .pending:
            return [.assessing, .queuedInline, .cancelled].contains(to)
        case .assessing:
            return [.runningParallel, .deferred, .queuedInline, .cancelled].contains(to)
        case .runningParallel:
            return [.verifying, .failed, .cancelled].contains(to)
        case .verifying:
            return [.done, .failed, .cancelled].contains(to)
        case .deferred:
            return [.assessing, .queuedInline, .cancelled].contains(to)
        case .queuedInline:
            return [.done, .failed, .cancelled].contains(to)
        case .interrupted:
            return [.assessing, .cancelled].contains(to)
        case .done, .failed, .cancelled:
            return false
        }
    }

    /// - Input: a task and the proposed status.
    /// - Output: true when the task moved; the task is untouched otherwise.
    /// - What: mutates the task when the edge is legal and stamps finishedAt
    /// - Dependencies: canTransition, isTerminal
    @discardableResult
    package static func transition(_ task: inout ExpectedTask, to status: ExpectedTask.Status) -> Bool {
        guard canTransition(from: task.status, to: status) else { return false }
        task.status = status
        if isTerminal(status) { task.finishedAt = Date() }
        return true
    }
}
