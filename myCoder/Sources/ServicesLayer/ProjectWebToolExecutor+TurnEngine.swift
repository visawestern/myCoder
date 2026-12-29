import Foundation
import MyCoderCore

/// Настоящий исполнитель инструментов уже умеет `execute(_:)` — движку этого
/// достаточно (книга, п. 3.1).
extension ProjectWebToolExecutor: TurnToolExecuting {
    /// - Input: вызов инструмента.
    /// - Output: true для независимых чтений.
    /// - What: мутации, сеть/браузер, вопросы и субагенты не параллелятся.
    /// - Dependencies: `WebToolAccessGate.isMutating`.
    package func canRunInParallel(_ call: WebToolCall) async -> Bool {
        guard !WebToolAccessGate.isMutating(call) else { return false }
        let parallelSafe: Set<String> = [
            "read_file", "list_dir", "grep", "glob", "code_search", "read_symbol",
            "git_status", "git_diff", "git_log", "todo_read", "task_list",
            "lsp", "skill", "wait_background", "list_background",
        ]
        return parallelSafe.contains(WebToolProtocolEmulator.canonicalized(call).name)
    }
}
