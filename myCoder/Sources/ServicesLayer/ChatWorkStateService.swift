import Foundation

import MyCoderCore
import MyCoderStorage
/// What the chat is doing right now, in one value: the orchestrator's eyes
/// for deciding whether a new directive may run in parallel, must wait for a
/// checkpoint, or can go straight into the main flow.
///
/// Pure data, assembled by `ChatWorkStateService` from stores the caller
/// already owns (no AppState dependency, so it is testable headless).
package struct ChatWorkSnapshot {
    package let sessionID: String
    package let isLoading: Bool
    /// Tool currently executing (last call without a result), if any.
    package let currentToolName: String?
    package let stage: WorkStage
    /// Files the running turn has already touched with mutating tools.
    package let filesTouchedThisTurn: Set<String>
    package let pendingApprovals: [PendingToolApproval]
    package let runningSubagents: [ChatSession]
    package let expectedTasks: [ExpectedTask]
    package let goalTitle: String?
    package let goalStep: String?
    package let gitBranch: String?
    package let gitDirtyFiles: Set<String>

    package init(sessionID: String, isLoading: Bool, currentToolName: String? = nil, stage: WorkStage, filesTouchedThisTurn: Set<String>, pendingApprovals: [PendingToolApproval], runningSubagents: [ChatSession], expectedTasks: [ExpectedTask], goalTitle: String? = nil, goalStep: String? = nil, gitBranch: String? = nil, gitDirtyFiles: Set<String>) {
        self.sessionID = sessionID
        self.isLoading = isLoading
        self.currentToolName = currentToolName
        self.stage = stage
        self.filesTouchedThisTurn = filesTouchedThisTurn
        self.pendingApprovals = pendingApprovals
        self.runningSubagents = runningSubagents
        self.expectedTasks = expectedTasks
        self.goalTitle = goalTitle
        self.goalStep = goalStep
        self.gitBranch = gitBranch
        self.gitDirtyFiles = gitDirtyFiles
    }

}

package enum ChatWorkStateService {

    /// Tool argument keys that carry a file path, most specific first.
    package static let pathArgumentKeys = ["file_path", "filePath", "path", "target_file", "notebook_path"]

    ///   sub-agents, expected tasks and optional goal/git context.
    ///   turn mutated; everything else is passed through as-is.
    /// - Input: the chat id, whether a turn runs, its messages, approvals,
    /// - Output: the snapshot.
    /// - What: derives the recent tool sequence and the files the running
    /// - Dependencies: WorkStageLogic, toolCalls, touchedFiles
    package static func snapshot(sessionID: String,
                         isLoading: Bool,
                         messages: [Message],
                         approvals: [PendingToolApproval] = [],
                         subagents: [ChatSession] = [],
                         expectedTasks: [ExpectedTask] = [],
                         goalTitle: String? = nil,
                         goalStep: String? = nil,
                         gitBranch: String? = nil,
                         gitDirtyFiles: Set<String> = []) -> ChatWorkSnapshot {
        let calls = toolCalls(in: messages)
        return ChatWorkSnapshot(
            sessionID: sessionID,
            isLoading: isLoading,
            // Текущий инструмент имеет смысл только у живого хода: у
            // простаивающего чата последний вызов без результата — это
            // оборванный прошлый ход, а у lite-истории из БД результата
            // нет ни у одного вызова. Без гейта фоновая директива вечно
            // выглядела «занятой» чужой историей (owner 14.12).
            currentToolName: isLoading ? calls.last(where: { $0.result == nil })?.name : nil,
            stage: WorkStageLogic.stage(recentToolNames: calls.map(\.name)),
            filesTouchedThisTurn: touchedFiles(in: calls),
            pendingApprovals: approvals,
            runningSubagents: subagents.filter {
                $0.subagentStatus == SubagentRunner.statusRunning
            },
            expectedTasks: expectedTasks,
            goalTitle: goalTitle,
            goalStep: goalStep,
            gitBranch: gitBranch,
            gitDirtyFiles: gitDirtyFiles
        )
    }

    package struct Call {
        package let name: String
        package let args: String
        package let result: String?

        package init(name: String, args: String, result: String? = nil) {
            self.name = name
            self.args = args
            self.result = result
        }

    }

    /// All tool calls of the transcript in arrival order.
    /// - Input: messages
    /// - Output: ordered tool calls
    /// - What: flattens tool-call parts of the transcript
    /// - Dependencies: MessagePartContent
    package static func toolCalls(in messages: [Message]) -> [Call] {
        var calls: [Call] = []
        for message in messages {
            for part in message.parts {
                if case .toolCall(let name, let args, let result, _) = part {
                    calls.append(Call(name: name, args: args, result: result))
                }
            }
        }
        return calls
    }

    /// Files mutated by this turn's calls. Only tools known to change files
    /// count; a read of a file is not a touch.
    /// - Input: calls
    /// - Output: mutated paths
    /// - What: keeps only mutating tools with a decodable path argument
    /// - Dependencies: WorkStageLogic.mutatingTools, pathArgumentKeys, arguments
    package static func touchedFiles(in calls: [Call]) -> Set<String> {
        var paths: Set<String> = []
        for call in calls {
            let name = call.name.lowercased()
            guard WorkStageLogic.mutatingTools.contains(name) else { continue }
            guard let args = arguments(from: call.args) else { continue }
            for key in pathArgumentKeys {
                if let path = args[key], !path.isEmpty {
                    paths.insert(path)
                    break
                }
            }
        }
        return paths
    }

    /// Files the chat worked with (read or changed), most recent first.
    /// - Input: messages of the chat
    /// - Output: path arguments of reading/mutating tool calls, newest first, unique
    /// - What: the next turn most likely needs the files the previous turns
    ///   touched; `ContextFocusFiles` turns them into index paths
    /// - Dependencies: toolCalls, WorkStageLogic tool sets, pathArgumentKeys
    package static func recentFiles(in messages: [Message], limit: Int) -> [String] {
        guard limit > 0 else { return [] }
        let relevant = WorkStageLogic.mutatingTools.union(["read_file", "read_symbol"])
        var paths: [String] = []
        var seen = Set<String>()
        for call in toolCalls(in: messages).reversed() {
            guard relevant.contains(call.name.lowercased()),
                  let args = arguments(from: call.args) else { continue }
            for key in pathArgumentKeys {
                if let path = args[key], !path.isEmpty {
                    if seen.insert(path).inserted { paths.append(path) }
                    break
                }
            }
            if paths.count >= limit { break }
        }
        return paths
    }

    /// Tool arguments are a JSON object string; a truncated payload yields nil
    /// instead of a made-up dictionary.
    /// - Input: raw JSON string
    /// - Output: string-valued dictionary or nil
    /// - What: decodes tool arguments without inventing values
    /// - Dependencies: JSONSerialization
    package static func arguments(from raw: String) -> [String: String]? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        var result: [String: String] = [:]
        for (key, value) in object {
            if let string = value as? String { result[key] = string }
        }
        return result
    }
}
