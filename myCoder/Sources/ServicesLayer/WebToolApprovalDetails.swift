import Foundation

import MyCoderCore
import MyCoderStorage
/// One argument row rendered in the approval dialog.
package struct WebToolApprovalParameter: Identifiable, Equatable {
    package let name: String
    package let value: String

    package init(name: String, value: String) {
        self.name = name
        self.value = value
    }

    package var id: String { name }
}

/// Human-readable description of a tool call that needs the user's explicit
/// consent. The local-model loop pauses BEFORE execution, shows this in an
/// inline card directly after the tool call, and only runs the tool after an
/// Allow verdict.
package struct WebToolApprovalDetails: Equatable {
    package let tool: String
    package let action: String
    package let location: String
    package let projectRoot: String
    package let parameters: [WebToolApprovalParameter]
    package let impact: String
    package let rationale: String?
    /// True when the call is a destructive shell command (`rm -rf`,
    /// `rsync --delete`, `migrate --force`, `DROP TABLE`, …). Such a call
    /// gets the RED confirmation card even at Full access.
    package let isDestructive: Bool
    /// Why the call is destructive; shown in the card.
    package let destructiveReason: String?

    package init(call: WebToolCall, projectRoot: String, modelContext: String = "") {
        let canonical = WebToolProtocolEmulator.canonicalized(call)
        let resolvedTool = WebEmulatedTool(rawValue: canonical.name)
        let arguments = resolvedTool.map {
            WebToolProtocolEmulator.normalizedArguments(for: $0, from: canonical.arguments)
        } ?? canonical.arguments

        self.tool = canonical.name
        self.projectRoot = projectRoot
        self.action = Self.action(for: resolvedTool, toolName: canonical.name)
        self.location = Self.location(for: resolvedTool, arguments: arguments, projectRoot: projectRoot)
        self.parameters = arguments.keys.sorted().map { key in
            WebToolApprovalParameter(name: key, value: Self.displayValue(key: key, raw: arguments[key] ?? ""))
        }
        self.impact = Self.impact(for: resolvedTool, arguments: arguments, projectRoot: projectRoot)
        self.rationale = Self.rationale(from: modelContext)
        let destructiveReason = WebToolAccessGate.destructiveReason(for: canonical)
        self.destructiveReason = destructiveReason
        self.isDestructive = destructiveReason != nil
    }

    /// Full text used by the inline approval card and the approval mailbox.
    package var formattedMessage: String {
        var lines = [
            "Tool: \(tool)",
            "Action: \(action)",
            "Location: \(location)",
            "Project: \(projectRoot)",
        ]
        if let destructiveReason {
            lines.append("Risk: DESTRUCTIVE — \(destructiveReason)")
        }
        if let rationale, !rationale.isEmpty {
            lines.append("Model context: \(rationale)")
        }
        if !parameters.isEmpty {
            lines.append("Parameters:")
            lines.append(contentsOf: parameters.map { "  - \($0.name) = \($0.value)" })
        }
        lines.append("Effect: \(impact)")
        lines.append("myCoder is paused until you choose Allow or Deny.")
        return lines.joined(separator: "\n")
    }

    // MARK: - Description building

    /// - Input: инструмент (или nil) и его имя.
    /// - Output: описание действия для карточки.
    /// - What: switch по инструменту, неизвестный описывает фразой.
    /// - Dependencies: `WebEmulatedTool`.
    private static func action(for tool: WebEmulatedTool?, toolName: String) -> String {
        guard let tool else { return "Run the \(toolName) tool (unrecognized by this build)." }
        switch tool {
        case .writeFile: return "Create or overwrite a file."
        case .appendFile: return "Append text to the end of an existing file."
        case .editFile: return "Replace an exact substring in an existing file."
        case .runCommand: return "Run a shell command on this machine."
        case .gitBranch: return "List or create git branches."
        case .gitCheckout: return "Switch the project to another git branch."
        case .gitCommit: return "Create a git commit."
        case .gitPush: return "Push local commits to a remote repository."
        case .gitPull: return "Pull remote commits into the current branch."
        case .gitInit: return "Initialize a git repository in the project."
        case .todoWrite: return "Write or update the session task checklist."
        case .taskCreate: return "Add a task to the session checklist."
        case .taskUpdate: return "Update a task in the session checklist or move a task of the execution plan."
        case .task: return "Launch a sub-agent for a complex task."
        default: return tool.description
        }
    }

    /// - Input: инструмент, аргументы, корень.
    /// - Output: строка расположения действия.
    /// - What: run_command показывает рабочий каталог, остальные — путь.
    /// - Dependencies: `WebEmulatedTool`.
    private static func location(for tool: WebEmulatedTool?,
                                 arguments: [String: String],
                                 projectRoot: String) -> String {
        if tool == .runCommand {
            return "Working directory: \(projectRoot)"
        }
        if let path = arguments["path"], !path.isEmpty {
            return path
        }
        return projectRoot
    }

    /// - Input: инструмент, аргументы, корень.
    /// - Output: описание последствий.
    /// - What: по типу инструмента объясняет, что изменится.
    /// - Dependencies: `WebEmulatedTool`.
    private static func impact(for tool: WebEmulatedTool?,
                               arguments: [String: String],
                               projectRoot: String) -> String {
        let path = arguments["path"] ?? projectRoot
        guard let tool else {
            return "The tool is not recognized by this build; below Full access it is gated for safety."
        }
        switch tool {
        case .writeFile:
            return "Creates or replaces \(path) with \(arguments["content"]?.count ?? 0) characters of content."
        case .appendFile:
            return "Appends \(arguments["content"]?.count ?? 0) characters to \(path)."
        case .editFile:
            return "Replaces \((arguments["old"] ?? "").count) characters with \((arguments["new"] ?? "").count) characters in \(path)."
        case .runCommand:
            return "The access level asks before commands: this is a permission check, not a danger verdict. The command runs with your user permissions and can change files or system state outside the project."
        case .gitCommit:
            return "Creates a git commit in \(projectRoot); commits become part of the project history."
        case .gitPush:
            return "Sends local commits to the configured remote; this publishes code outside this machine."
        case .gitPull:
            return "Fetches and merges remote commits into the current branch."
        case .gitInit:
            return "Creates a .git repository in \(projectRoot); existing files are not modified."
        case .gitBranch, .gitCheckout:
            return "Changes git branch state in \(projectRoot)."
        case .todoWrite, .taskCreate, .taskUpdate:
            return "Changes the session task checklist only (a plan task id moves the task's status in the execution plan)."
        case .task:
            return "Starts a sub-agent that may make further tool calls against this project."
        default:
            return "Runs \(tool.rawValue) against \(projectRoot)."
        }
    }

    /// - Input: контекст модели.
    /// - Output: очищенное пояснение или nil.
    /// - What: вырезает tool-блоки и лишние пробелы.
    /// - Dependencies: `NSRegularExpression`.
    private static func rationale(from modelContext: String) -> String? {
        var text = modelContext
        if let regex = try? NSRegularExpression(pattern: "```tool[\\s\\S]*?```") {
            let range = NSRange(location: 0, length: (text as NSString).length)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return bounded(trimmed, limit: 600)
    }

    /// - Input: ключ и сырое значение.
    /// - Output: безопасное отображаемое значение.
    /// - What: секреты редактирует, длинные тексты экранирует и обрезает.
    /// - Dependencies: `isSensitive`, `escapedPreview`, `bounded`.
    private static func displayValue(key: String, raw: String) -> String {
        if isSensitive(key: key) { return "<redacted>" }
        switch key {
        case "content", "old", "new", "prompt":
            return "\"\(escapedPreview(raw, limit: 160))\" (\(raw.count) chars)"
        case "command":
            return bounded(raw, limit: 2_000)
        default:
            return bounded(raw, limit: 500)
        }
    }

    /// - Input: ключ.
    /// - Output: true, если ключ похож на секрет.
    /// - What: ищет password/token/secret/api_key/… в lowercase.
    /// - Dependencies: нет.
    private static func isSensitive(key: String) -> Bool {
        let lower = key.lowercased()
        return ["password", "token", "secret", "api_key", "apikey", "authorization"]
            .contains { lower.contains($0) }
    }

    /// - Input: строка и лимит.
    /// - Output: экранированный и обрезанный preview.
    /// - What: экранирует `\`, переводы строк и кавычки, затем обрезает.
    /// - Dependencies: `bounded`.
    private static func escapedPreview(_ raw: String, limit: Int) -> String {
        let escaped = raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return bounded(escaped, limit: limit)
    }

    /// - Input: строка и лимит.
    /// - Output: строка не длиннее лимита с пометкой длины при обрезке.
    /// - What: обрезает по prefix.
    /// - Dependencies: нет.
    private static func bounded(_ raw: String, limit: Int) -> String {
        guard raw.count > limit else { return raw }
        return String(raw.prefix(limit)) + "… (\(raw.count) chars)"
    }
}
