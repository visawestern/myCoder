import Foundation

/// One normalized tool call. Host and emulated tools use strings; a native
/// external MCP call also carries its JSON arguments for the runtime.
package struct WebToolCall: Equatable, Sendable {
    package let name: String
    package let arguments: [String: String]
    package let nativeMCPArguments: [String: JSONValue]?

    package init(name: String, arguments: [String: String]) {
        self.name = name
        self.arguments = arguments
        self.nativeMCPArguments = nil
    }

    /// Keep the shown JSON values tied to what will be sent to MCP.
    /// Quotes distinguish text such as "true" from the boolean true.
    package init(name: String, nativeMCPArguments: [String: JSONValue]) {
        self.name = name
        self.arguments = nativeMCPArguments.mapValues(\.jsonText)
        self.nativeMCPArguments = nativeMCPArguments
    }
}

/// A tool block the model emitted that could not become an executable call.
/// The driver feeds it back as a `tool_result` error instead of dropping it,
/// so one malformed call never stalls the turn.
package struct WebToolCallParseIssue: Equatable {
    /// The tool name recovered from the broken block, or "tool" when unknown.
    package let toolName: String
    /// What exactly is wrong with the block (unclosed brace, unterminated
    /// string, unknown tool name, ...).
    package let reason: String
    /// The offending block, truncated for logs and feedback.
    package let raw: String

    package init(toolName: String, reason: String, raw: String) {
        self.toolName = toolName
        self.reason = reason
        self.raw = raw
    }
}

/// The set of tools we teach a plain web chat to "call" so it behaves like a
/// real coding agent (plan Блок 2 п.12). These map 1:1 to the app's real
/// tool executors (read_file/write_file/etc.).
package enum WebEmulatedTool: String, CaseIterable, Sendable {
    case readFile = "read_file"
    case writeFile = "write_file"
    case appendFile = "append_file"
    case editFile = "edit_file"
    case listDir = "list_dir"
    case grep = "grep"
    case runCommand = "run_command"
    // Git operations
    case gitStatus = "git_status"
    case gitDiff = "git_diff"
    case gitLog = "git_log"
    case gitBranch = "git_branch"
    case gitCheckout = "git_checkout"
    case gitCommit = "git_commit"
    case gitPush = "git_push"
    case gitPull = "git_pull"
    case gitInit = "git_init"
    // File search & glob
    case glob = "glob"
    // Project code graph (symbols + edges), built by the host from source.
    case codeSearch = "code_search"
    case readSymbol = "read_symbol"
    // Language-server intelligence (diagnostics, definition, references,
    // hover, completion) from the real LSP servers enabled in Settings.
    case lsp = "lsp"
    case todoRead = "todo_read"
    case todoWrite = "todo_write"
    // Sub-agent / task tool
    case task = "task"
    // Web fetch (Claude Code WebFetch parity)
    case webFetch = "web_fetch"
    // Advanced browser fetch: full DOM access (script), selector reads, link
    // clicks and screenshots through the AntiBrowser REST engine.
    case browserFetch = "browser_fetch"
    // Интернет-поиск: HTML-выдача DuckDuckGo без API-ключа (WebSearchLogic).
    case webSearch = "web_search"
    // Installed skill lookup (Claude Code Skill parity)
    case skill = "skill"
    // Granular task tools (Claude Code TaskCreate/List/Update parity),
    // backed by the same todo store as todo_read/todo_write.
    case taskCreate = "task_create"
    case taskList = "task_list"
    case taskUpdate = "task_update"
    // Асинхронные фоновые задачи (owner 2026-12-08): run_command с
    // background=true стартует процесс и сразу возвращает id, результат
    // забирается wait_background (или приходит в чат по завершении).
    case waitBackground = "wait_background"
    case listBackground = "list_background"
    // Интерактивный вопрос пользователю: карточка выбора появляется в чате,
    // ответ возвращается модели как результат тула. Не мутирует систему.
    case askUser = "ask_user"

    package var argumentSchema: String {
        switch self {
        case .readFile: return #"{"path": "<relative path>", "limit": "<optional max lines>", "offset": "<optional 1-based first line>"}"#
        case .writeFile: return #"{"path": "<relative path>", "content": "<file content>"}"#
        case .appendFile: return #"{"path": "<relative path>", "content": "<text to append>"}"#
        case .editFile: return #"{"path": "<relative path>", "old": "<text>", "new": "<text>"}"#
        case .listDir: return #"{"path": "<relative path>"}"#
        case .grep: return #"{"pattern": "<regex>", "path": "<relative path>"}"#
        case .runCommand: return #"{"command": "<shell command>", "background": "<true = async, returns id>"}"#
        case .gitStatus: return #"{"path": "<relative path>"}"#
        case .gitDiff: return #"{"path": "<relative path>", "staged": <bool>}"#
        case .gitLog: return #"{"path": "<relative path>", "limit": <int>}"#
        case .gitBranch: return #"{"branch": "<branch name>", "create": <bool>}"#
        case .gitCheckout: return #"{"branch": "<branch name>"}"#
        case .gitCommit: return #"{"message": "<commit message>", "addAll": <bool>}"#
        case .gitPush: return #"{"remote": "<remote name>", "branch": "<branch name>"}"#
        case .gitPull: return #"{"remote": "<remote name>", "branch": "<branch name>"}"#
        case .gitInit: return #"{}"#
        case .glob: return #"{"pattern": "<glob pattern>", "path": "<relative path>"}"#
        case .codeSearch: return #"{"query": "<symbol name or code text>", "limit": "<optional max hits>"}"#
        case .readSymbol: return #"{"id": "<code_search id>", "path": "...", "name": "...", "line": 1}"#
        case .lsp: return #"{"operation": "diagnostics|definition|references|hover|completion", "path": "...", "line": 1}"#
        case .todoRead: return #"{}"#
        case .todoWrite: return #"{"todos": [{"id": "<id>", "content": "<text>", "status": "<pending|in_progress|completed>"}]}"#
        case .task: return #"{"description": "<task description>", "prompt": "<detailed prompt>", "subagentType": "<general|code|debug|review>"}"#
        case .webFetch: return #"{"url": "<http(s) URL>", "limit": "<optional max chars>"}"#
        case .browserFetch: return #"{"url": "<http(s) URL>", "selector": "<CSS>", "script": "<JS>", "click": "<CSS>", "screenshot": "<1/true>", "limit": "<optional max chars>"}"#
        case .webSearch: return #"{"query": "<search text>"}"#
        case .skill: return #"{"name": "<installed skill id> (omit to list installed skills)"}"#
        case .taskCreate: return #"{"content": "<task text>", "status": "<optional pending|in_progress|completed>"}"#
        case .taskList: return #"{}"#
        case .taskUpdate: return #"{"id": "<todo id or plan task id>", "content": "<optional new text>", "status": "<optional pending|in_progress|completed>"}"#
        case .waitBackground: return #"{"id": "<task id>"}"#
        case .listBackground: return #"{}"#
        case .askUser: return #"{"question":"<text>","options":["a","b"],"multiple":true} | {"questions":[{"question":"<text>","options":["a"]}]}"#
        }
    }

    package var description: String {
        switch self {
        case .readFile: return "Read a file's contents. Page large files with 'limit' (max lines) + 'offset' (1-based first line)."
        case .writeFile: return "Create or overwrite a file."
        case .appendFile: return "Append text to the end of a file (creates it if missing)."
        case .editFile: return "Replace an exact substring in a file."
        case .listDir: return "List entries of a directory."
        case .grep: return "Search files for a regex pattern."
        case .runCommand: return "Run a shell command (requires approval). With \"background\": true it starts asynchronously and returns the task id at once — only for long-running servers, watchers and builds; short commands run synchronously regardless. Fetch the result later with wait_background."
        case .waitBackground: return "Wait for a background task (started via run_command background=true) and return its output and exit code."
        case .listBackground: return "List this chat's background tasks with ids and states."
        case .gitStatus: return "Show git status (modified, staged, untracked files)."
        case .gitDiff: return "Show git diff (staged or unstaged)."
        case .gitLog: return "Show git commit history."
        case .gitBranch: return "List or create git branches."
        case .gitCheckout: return "Switch git branch."
        case .gitCommit: return "Create a git commit."
        case .gitPush: return "Push commits to remote."
        case .gitPull: return "Pull commits from remote."
        case .gitInit: return "Create a git repository in the project (git init)."
        case .glob: return "Find files matching a glob pattern."
        case .codeSearch: return "Search the project code graph for functions, types and variables; returns exact line ranges and graph neighbors."
        case .readSymbol: return "Read one indexed symbol by id (or path + name) with its exact line range; refuses stale line numbers."
        case .lsp: return "Ask the real language server about a file: diagnostics (errors/warnings), definition, references, hover or completion at a 1-based line/column."
        case .todoRead: return "Read the current execution plan and todo checklist."
        case .todoWrite: return "Write/update the todo checklist (replaces the whole list)."
        case .task: return "Launch a sub-agent for a complex task (runs in background, returns result)."
        case .webFetch: return "Fetch a web page as text (http/https only, bounded)."
        case .browserFetch: return "Fetch a web page through the browser engine: navigate, optionally click a selector, then return page text (or a CSS selector's text, or a JS expression result) and optionally a screenshot. Full DOM access via 'script'."
        case .webSearch: return "Search the internet and return a list of result titles, URLs and snippets."
        case .skill: return "Show an installed skill's instructions (omit name to list skills)."
        case .taskCreate: return "Add one task to the checklist."
        case .taskList: return "List checklist tasks."
        case .taskUpdate: return "Update one checklist task by id."
        case .askUser: return "Interactive question with selectable options; answers return as the tool result. Pass {question, options} or a \"questions\" array."
        }
    }

    /// Harness-tax C2: the always-loaded core. Five tools cover the
    /// read→edit→verify loop; everything else loads on request so the
    /// initial context stays small (Pi-style minimal profile).
    package var isCore: Bool {
        switch self {
        case .readFile, .writeFile, .appendFile, .editFile, .listDir, .runCommand:
            return true
        default:
            return false
        }
    }
}

/// Harness-tax C2: which tools ship inline in the preamble per profile.
/// `unknown` (legacy rows) behaves like `full` — no behavior change for
/// existing callers until a profile is explicitly chosen (C4).
extension HarnessProfile {
    package var tools: [WebEmulatedTool] {
        switch self {
        case .minimal:
            return WebEmulatedTool.allCases.filter { $0.isCore }
        case .standard:
            let extra: Set<String> = [
                "grep", "glob", "git_status", "git_diff", "todo_read", "todo_write",
                "code_search", "read_symbol"
            ]
            return WebEmulatedTool.allCases.filter { $0.isCore || extra.contains($0.rawValue) }
        case .full, .unknown:
            return WebEmulatedTool.allCases
        }
    }
}

/// Emulates a tool-calling protocol over a plain web chat that has no native
/// tool support (plan Раздел 12 Блок 2). The model is instructed via a system
/// preamble to emit strict ```tool blocks; we parse them, execute locally, and
/// feed ```tool_result back so it continues — an agentic loop over web chat.
package enum WebToolProtocolEmulator {

    /// System preamble teaching the model the strict tool-call format.
    /// Mirrors the OpenCode (anomalyco/opencode) system-prompt structure: an
    /// identity + role line, environment context (working directory, git, date),
    /// a tool-usage policy, the exact tool-call wire format, and the full tool
    /// list. Web chat has no native tool API, so the host emulates one and the
    /// model must announce each tool call in a parseable block.
    ///
    /// Harness-tax C2: `profile` selects how many tools ship inline —
    /// `.minimal` lists only the 5 core tools and names the rest on one
    /// "not in this turn's contract" line (no schema is promised for them:
    /// the host has no on-request schema delivery).
    /// `nil` (default) preserves the legacy full-list behavior exactly.
    /// `budgetBytes` caps the total size by truncating the tail of
    /// `userSystemPrompt` (marked); the wire format is never cut.
    /// - Input: `tools` — [WebEmulatedTool], `userSystemPrompt` — String, `projectRoot` — String, `directory` — String, `isGitRepo` — Bool, `date` — Date, `profile` — HarnessProfile?, `budgetBytes` — Int?
    /// - Output: String
    /// - What: System preamble teaching the model the strict tool-call format. Mirrors the OpenCode (anomalyco/opencode) system-prompt structure: an identity + role line, environment context (working directory, git, date), a tool-usage policy, the exact tool-call wire format, and the full tool list. Web chat has no native tool API, so the host emulates one and the model must announce each tool call in a parseable block.
    /// - Dependencies: `WebEmulatedTool`, `WebEmulatedTool.allCases`, `HarnessProfile`
    package static func systemPreamble(tools: [WebEmulatedTool] = WebEmulatedTool.allCases,
                               userSystemPrompt: String = "",
                               projectRoot: String = "",
                               directory: String = "",
                               isGitRepo: Bool = false,
                               date: Date = Date(),
                               profile: HarnessProfile? = nil,
                               budgetBytes: Int? = nil,
                               conversationFirst: Bool = false) -> String {
        // Audit 2026-09-08 (Kimi): vendors convert pastes over ~4000 bytes
        // into .txt attachments, and free web models answer each split part
        // instead of honoring the continuation header — so the preamble MUST
        // ship as ONE message under 3900 bytes. Compact form, same wire
        // protocol (```tool blocks + tool_result feedback).
        let listed = profile.map { $0.tools } ?? tools
        let listedNames = Set(listed.map(\.rawValue))
        let onRequest = WebEmulatedTool.allCases.filter { !listedNames.contains($0.rawValue) }
        var prompt = userSystemPrompt
        if let budget = budgetBytes {
            // Reserve room for everything except the user prompt: build once
            // without it, then fit the tail of the prompt into the remainder.
            let base = buildPreambleLines(userSystemPrompt: "", projectRoot: projectRoot,
                                          directory: directory, isGitRepo: isGitRepo, date: date,
                                          listed: listed, onRequest: onRequest, conversationFirst: conversationFirst)
                .joined(separator: "\n").utf8.count
            let room = max(0, budget - base)
            if prompt.utf8.count > room {
                var cut = prompt
                let target = max(0, room - 14)
                while cut.utf8.count > target && !cut.isEmpty {
                    cut.removeLast(max(1, (cut.utf8.count - target) / 2))
                }
                prompt = cut + "\n[truncated]"
            }
        }
        return buildPreambleLines(userSystemPrompt: prompt, projectRoot: projectRoot,
                                  directory: directory, isGitRepo: isGitRepo, date: date,
                                  listed: listed, onRequest: onRequest, conversationFirst: conversationFirst)
            .joined(separator: "\n")
    }

    /// - Input: системный промпт, корень, каталог, флаг git, дата, два набора тулов.
    /// - Output: строки преамбулы промпта.
    /// - What: собирает окружение и списки доступных и запрошенных инструментов.
    /// - Dependencies: `WebEmulatedTool`, `Date`.
    private static func buildPreambleLines(userSystemPrompt: String,
                                           projectRoot: String,
                                           directory: String,
                                           isGitRepo: Bool,
                                           date: Date,
                                           listed: [WebEmulatedTool],
                                           onRequest: [WebEmulatedTool],
                                           conversationFirst: Bool) -> [String] {
        var lines: [String] = []
        if !userSystemPrompt.isEmpty {
            lines.append(userSystemPrompt)
            lines.append("")
        }
        if conversationFirst {
            lines.append("You are an assistant in a conversation with no project selected. Reply in the user's language. Answer ordinary questions from the conversation. Use tools only when needed for the user's actual request or an established task in this chat. A bare status or continue request with no established subject calls for one focused clarification, not environment or filesystem exploration. Never claim a tool ran before its result.")
        } else if !listed.contains(.listDir) {
            lines.append("The host runs the listed tools locally. Never claim a tool ran before you see its result.")
        } else if onRequest.isEmpty {
            // Full-profile identity: compact but keeps every live-proven
            // refusal guard (role, bridge, not-sandboxed, verify-with-
            // list_dir, never-claim-ran). The old long form pushed the
            // first-turn preamble over the vendor paste budget (Kimi ~4000B)
            // and split the tool contract into continuation parts (user
            // report 2026-10-30 — prompt chunked at 4047B).
            lines.append("You are Claude Code, the agentic coding assistant in the user's project via a tool bridge. The host runs every tool block locally and returns the result. You are NOT sandboxed, never claim missing file access (verify with list_dir), never claim a tool ran before you see its result.")
        } else {
            // Harness-tax C4: compact identity for slim profiles. Keeps every
            // live-proven refusal guard (role, bridge, not-sandboxed,
            // verify-with-list_dir, never-claim-ran) at ~40% of the bytes.
            lines.append("You are the agentic coding assistant in the user's project. The host runs every tool block you emit locally and returns the result — you are NOT sandboxed, never claim missing file access (verify with one list_dir block instead of refusing). Never claim a tool ran before you see its result.")
        }
        let dir = directory.isEmpty ? (projectRoot.isEmpty ? "." : projectRoot) : directory
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        if conversationFirst {
            lines.append("No project selected · date: \(fmt.string(from: date))")
        } else {
            lines.append("cwd: \(dir) · git: \(isGitRepo ? "yes" : "no") · date: \(fmt.string(from: date))")
        }
        lines.append(conversationFirst
            ? "If a tool is needed for the task, invoke it by replying with ONE form, then WAIT for the result:"
            : "Invoke a tool by replying with ONE form, then WAIT for the result:")
        lines.append("```tool")
        lines.append(#"{"name": "<tool_name>", "args": { ... }}"#)
        lines.append("```")
        lines.append("or XML form: <tool_name>k=v k=v</tool_name>")
        // Audit 2026-09-09 (ChatGPT/Claude live): an abstract "<tool_name>"
        // example alone lets models narrate refusal ("no list_dir in my
        // tools") instead of emitting. A concrete minimal example plus an
        // explicit no-narration rule makes them emit the block (live: Claude
        // emitted list_dir verbatim after the same demand).
        if !conversationFirst, listed.contains(.listDir) {
            lines.append("Concrete example (list cwd):")
            lines.append("```tool")
            lines.append(#"{"name": "list_dir", "args": {"path": "."}}"#)
            lines.append("```")
        }
        if conversationFirst {
            lines.append("Rules: only use listed tools if required by the task. Do not enumerate directories, run commands, or test access merely to start a conversation. For an explicitly requested read, use the intended path unchanged, then wait for the result. The host enforces all existing permissions; do not infer approval or invent results. If no tool is needed, reply without a tool block.")
        } else {
            lines.append("Rules: every listed tool IS available — never say it is missing, never refuse as sandboxed, never narrate tool use, never invent results. Emit a tool block when needed, then wait for its result.")
            lines.append("Paths outside the project are not yours to judge — emit the absolute path and let the host decide (it asks the user or returns a validation error). Never refuse because a path is outside the working directory.")
        }
        let listedNames2 = Set(listed.map(\.rawValue))
        let inspectors = ["read_file", "list_dir", "grep", "glob"].filter { listedNames2.contains($0) }
        var policy = conversationFirst
            ? "For an established task that actually needs file evidence only: inspect specifically relevant paths (\(inspectors.joined(separator: "/")))"
            : "Policy: inspect first (\(inspectors.joined(separator: "/")))"
        if listedNames2.contains("write_file") || listedNames2.contains("edit_file") {
            policy += "; write via " + ["write_file", "edit_file"].filter(listedNames2.contains).joined(separator: "/")
        }
        if listedNames2.contains("run_command") {
            policy += "; run_command never runs git"
            if listed.contains(.waitBackground) {
                policy += " (background=true is async; wait_background waits)"
            }
        }
        if listedNames2.contains("git_status") {
            policy += "; git_* for VCS"
        }
        if listedNames2.contains("todo_read") {
            policy += "; todo_* for the checklist (todo_read also shows the plan)"
        }
        if listed.contains(.readFile) { policy += ". Page large files with read_file offset/limit" }
        policy += ". When done, reply without a tool block."
        lines.append(policy)
        lines.append("Tools:")
        for tool in listed {
            lines.append("- \(tool.rawValue) args: \(tool.argumentSchema)")
        }
        if !onRequest.isEmpty {
            // Без ложного обещания «назови инструмент — пришлём схему»: такого
            // механизма в хосте нет. Инструменты подбираются заново под каждый
            // запрос, поэтому не вошедшие в этот ход просто названы.
            lines.append("Not in this turn's contract: \(onRequest.map(\.rawValue).joined(separator: ", ")).")
        }
        return lines
    }


}

package enum WebToolValidationError: Error, Equatable {
    case pathEscapesProject(String)
    case unknownTool(String)
    case incompleteJSON
    /// Deterministic schema violation: the call misses a required argument
    /// or a value is outside the tool's allowed domain (directive
    /// 2026-11-13, план п.8 — validated before execution, no model needed).
    case invalidArguments(String)
}
