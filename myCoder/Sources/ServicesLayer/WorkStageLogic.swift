import Foundation

import MyCoderCore
import MyCoderStorage
/// Coarse stage of the work in a chat, inferred from the most recent tool
/// calls. The orchestrator uses it to judge whether a new directive can run
/// alongside the current turn or must wait.
package enum WorkStage: String, CaseIterable {
    case research
    case implement
    case test
    case review
    case commit
    case unknown
}

package enum WorkStageLogic {

    package static let readingTools: Set<String> = [
        "read_file", "list_dir", "grep", "glob", "code_search", "read_symbol",
        "web_fetch", "web_search", "skill", "todo_read", "task_list",
    ]

    package static let mutatingTools: Set<String> = [
        "write_file", "append_file", "edit_file", "apply_patch", "str_replace", "multi_edit",
        "notebook_edit", "task_create", "task_update",
    ]

    package static let testTools: Set<String> = ["run_command"]

    ///   git reads, then shell, then edits, then reads. Unknown tools are
    ///   skipped, an empty list is `.unknown`.
    /// - Input: tool names in arrival order (oldest first).
    /// - Output: the stage of the newest meaningful call.
    /// - What: scans from the end; git commit/push wins over everything, then
    /// - Dependencies: readingTools, mutatingTools, testTools
    package static func stage(recentToolNames: [String]) -> WorkStage {
        for raw in recentToolNames.reversed() {
            let name = raw.lowercased()
            if name.contains("git") {
                return (name.contains("commit") || name.contains("push")) ? .commit : .review
            }
            if testTools.contains(name) { return .test }
            if mutatingTools.contains(name) { return .implement }
            if readingTools.contains(name) { return .research }
        }
        return .unknown
    }
}
