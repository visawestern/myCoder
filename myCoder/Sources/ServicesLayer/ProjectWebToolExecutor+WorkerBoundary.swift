import Foundation

import MyCoderCore
import MyCoderStorage
/// Worker and commit-gate checks, kept out of the main executor file (module
/// size budget). Both read injected state from the executor instance.
extension ProjectWebToolExecutor {

    /// - Input: none
    /// - Output: the refusal text, or nil when commit/push may run.
    /// - What: commit gate over the injected tasks; без инъекции — дефолт
    ///   по своим задачам из БД (F-MD-6: web-путь раньше обходил гейт молча).
    /// - Dependencies: expectedTaskGate, CommitGateLogic, DatabaseBridge
    package func expectedTaskBlock() -> String? {
        let tasks = expectedTaskGate?() ?? defaultGateTasks()
        let blocking = CommitGateLogic.blockingTasks(tasks)
        return blocking.isEmpty ? nil : CommitGateLogic.blockedMessage(blocking)
    }

    /// - Input: none.
    /// - Output: задачи этой сессии из базы для гейта по умолчанию.
    /// - What: чтение напрямую из БД — безопасно вне MainActor (стор сам @MainActor).
    /// - Dependencies: `DatabaseBridge`.
    private func defaultGateTasks() -> [ExpectedTask] {
        guard let sessionId, !sessionId.isEmpty else { return [] }
        return DatabaseBridge.shared.allExpectedTasks().filter { $0.sessionID == sessionId }
    }

    ///   worktree (or no worktree is configured).
    ///   checked by the conservative `WorkerAccessPolicy.decideCommand`.
    /// - Input: canonical tool and normalized call.
    /// - Output: refusal text, or nil when the call stays inside the worker
    /// - What: file path arguments are checked exactly; a shell command is
    /// - Dependencies: WorkerAccessPolicy, workerWorktreeRoot
    package func workerBoundaryDenial(tool: WebEmulatedTool, call: WebToolCall) -> String? {
        guard let root = workerWorktreeRoot, !root.isEmpty else { return nil }
        if tool == .runCommand {
            let command = call.arguments["command"] ?? ""
            if case .deny(let reason) = WorkerAccessPolicy.decideCommand(command, worktreeRoot: root) {
                return "denied: \(reason)"
            }
            return nil
        }
        let pathKeys = ["path", "file_path", "filePath", "target_file", "notebook_path", "directory"]
        for key in pathKeys {
            guard let value = call.arguments[key], !value.isEmpty else { continue }
            if case .deny(let reason) = WorkerAccessPolicy.decide(path: value, worktreeRoot: root) {
                return "denied: \(reason)"
            }
        }
        return nil
    }
}
