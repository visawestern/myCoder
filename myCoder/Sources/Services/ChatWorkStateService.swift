import Foundation

/// What the chat is doing right now, in one value: the orchestrator's eyes
/// for deciding whether a new directive may run in parallel, must wait for a
/// checkpoint, or can go straight into the main flow.
///
/// Pure data, assembled by `ChatWorkStateService` from stores the caller
/// already owns (no AppState dependency, so it is testable headless).
struct ChatWorkSnapshot {
    let sessionID: String
    let isLoading: Bool
    /// Tool currently executing (last call without a result), if any.
    let currentToolName: String?
    let stage: WorkStage
    /// Files the running turn has already touched with mutating tools.
    let filesTouchedThisTurn: Set<String>
    let pendingApprovals: [PendingToolApproval]
    let runningSubagents: [ChatSession]
    let expectedTasks: [ExpectedTask]
    let goalTitle: String?
    let goalStep: String?
    let gitBranch: String?
    let gitDirtyFiles: Set<String>
}

enum ChatWorkStateService {

    /// Tool argument keys that carry a file path, most specific first.
    static let pathArgumentKeys = ["file_path", "filePath", "path", "target_file", "notebook_path"]

    ///   sub-agents, expected tasks and optional goal/git context.
    ///   turn mutated; everything else is passed through as-is.
    /// - Input: the chat id, whether a turn runs, its messages, approvals,
    /// - Output: the snapshot.
    /// - What: derives the recent tool sequence and the files the running
/// - Dependencies: WorkStageLogic, toolCalls, touchedFiles
    static func snapshot(sessionID: String,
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

    struct Call {
        let name: String
        let args: String
        let result: String?
    }

    /// All tool calls of the transcript in arrival order.
/// - Input: messages
/// - Output: ordered tool calls
/// - What: flattens tool-call parts of the transcript
/// - Dependencies: MessagePartContent
    static func toolCalls(in messages: [Message]) -> [Call] {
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
    static func touchedFiles(in calls: [Call]) -> Set<String> {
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

    /// Tool arguments are a JSON object string; a truncated payload yields nil
    /// instead of a made-up dictionary.
/// - Input: raw JSON string
/// - Output: string-valued dictionary or nil
/// - What: decodes tool arguments without inventing values
/// - Dependencies: JSONSerialization
    static func arguments(from raw: String) -> [String: String]? {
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
