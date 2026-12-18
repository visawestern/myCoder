import Foundation

import MyCoderCore
import MyCoderStorage
/// Detailed, generated documentation for the emulated executor. Kept separate
/// from the compact web preamble so its existing paste budgets stay unchanged.
package enum ToolInstructionGuide {
    /// - Input: нет.
    /// - Output: текст инструкции по всем инструментам в build-режиме.
    /// - What: делегирует перегрузке с `allCases` и `.build`.
    /// - Dependencies: `WebEmulatedTool`, `build(tools:agentMode:)`.
    package static func build() -> String {
        build(tools: WebEmulatedTool.allCases, agentMode: .build)
    }

    /// - Input: `tool` — инструмент.
    /// - Output: подсказка по его параметрам.
    /// - What: возвращает описание аргументов и ограничений для конкретного тула.
    /// - Dependencies: `WebEmulatedTool`.
    package static func notes(for tool: WebEmulatedTool) -> String {
        switch tool {
        case .readFile:
            return "path selects the file; offset is 1-based and limit counts lines. Page long files using successive windows. Image files return an ATTACHED_IMAGE marker instead of text."
        case .writeFile:
            return "path selects the destination and content is its complete replacement text. Parent directories are created if needed. Read existing content before overwriting a file. In plan mode only plan files (plan.md, docs/detailed-plan.md, plan:// paths) may be written and they land only in this chat's memory; a write to any other path is rejected and stored nowhere — stop and ask the user to switch to Coding mode."
        case .appendFile:
            return "path selects the file and content is appended to its end; a missing file is created. Use it to write a large file in parts after the first write_file. In plan mode only plan files may be written, in this chat's memory."
        case .editFile:
            return "old must match exactly once, including whitespace. new replaces that one occurrence; empty old, identical old/new, missing matches and ambiguous matches return errors. Read the current file before retrying."
        case .listDir:
            return "path selects the directory; omitted path means the working directory. The result lists entry names."
        case .grep:
            return "pattern is the search expression; path scopes the search to a file or directory and defaults to the working directory. Inspect returned matches before editing."
        case .runCommand:
            return "command is shell text executed in the configured working directory with bounded execution. Check output and exit status. Read-only recognition is host policy; do not assume a command bypasses approval. With background=true the command starts asynchronously and the result immediately carries id=<uuid>; collect it later with wait_background (other independent calls can run meanwhile). The host decides: long-running servers and watchers (dev servers, http.server, tail -f, watch modes) always start in the background; builds, tests and every other command always run synchronously, even with background=true, because the next step depends on their result. Shell commands never see plan:// virtual plan files."
        case .waitBackground:
            return "id is the background task id returned by a background run_command start (id=<uuid>). Waits for completion and returns output plus exit code; timeout_seconds optionally bounds the wait and reports still-running instead of blocking forever. Unknown or another chat's id is an error; use list_background to see this chat's ids."
        case .listBackground:
            return "No arguments. Lists this chat's background tasks with ids, state (running/finished + exit code) and command titles."
        case .gitStatus:
            return "Runs Git status in the configured project working directory. The current executor does not use path to select another repository or filter this output."
        case .gitDiff:
            return "staged=true selects the staged diff; otherwise the unstaged diff is returned. The current executor does not use path to filter this output."
        case .gitLog:
            return "limit bounds the number of commits (default 10). The current executor does not use path to filter commit history."
        case .gitBranch:
            return "With create=true and branch set, create a branch; otherwise list branches. Inspect repository state before changing it."
        case .gitCheckout:
            return "branch names the branch to switch to. Check the result for conflicts or dirty-worktree restrictions."
        case .gitCommit:
            return "message is the commit message. addAll=true stages all changes before committing; omit it to commit already staged changes. Inspect the diff before requesting a commit."
        case .gitPush:
            return "remote defaults to origin; branch optionally names the branch. This changes the remote repository and remains subject to host permission."
        case .gitPull:
            return "remote defaults to origin; branch optionally names the branch. Inspect the outcome for conflicts before continuing work."
        case .gitInit:
            return "No arguments. Creates a .git repository in the project root when absent; safe to call on an existing repository (git init is idempotent). Only git commit, push and init run without the user's direct permission."
        case .glob:
            return "pattern is a glob such as **/*.swift, not a regex. path chooses the search root and defaults to the working directory."
        case .codeSearch:
            return "query selects indexed symbols or code terms; limit bounds hits. Inspect incoming/outgoing graph neighbors and their confidence: heuristic links require confirmation from source."
        case .readSymbol:
            return "Use an id returned by code_search, or path plus name (optionally line to disambiguate). The host verifies current file content and refuses stale line numbers; refresh the search after a stale result."
        case .lsp:
            return "operation is diagnostics, definition, references, hover or completion. path selects the file; line and column are 1-based and default to 1:1. diagnostics waits for the language server to publish after the file changes; definition, references, hover and completion answer at that exact position. Requires an enabled server for the file's language in Settings → LSP."
        case .todoRead:
            return "No arguments. Read current task/checklist state before replacing or changing it."
        case .todoWrite:
            return "todos is the COMPLETE replacement list passed as a real JSON array (not key=value plist form). Each object needs non-empty string \"id\" and \"content\"; optional \"status\" is exactly \"pending\", \"in_progress\" or \"completed\". Preserve unrelated tasks when updating; output only valid JSON. Example: {\"todos\": [{\"id\": \"1\", \"content\": \"сделать X\", \"status\": \"pending\"}]}."
        case .task:
            return "description labels the task and prompt supplies the full delegated objective and constraints. subagentType names the requested role; actual runner availability and behavior depend on the active transport. Use the returned result as evidence."
        case .webFetch:
            return "url must use http/https. limit optionally bounds returned characters. This retrieves text over HTTP; use browser_fetch for DOM interaction or a browser screenshot."
        case .browserFetch:
            return """
            url must use http/https and navigates on every call. click runs before reading: click is a CSS selector for a page element. selector chooses an element's text; script is a JavaScript expression evaluated in the page; selector and script are mutually exclusive. With neither, return page text. limit bounds returned text for page/selector reads, not the serialized script result or image. screenshot=true requests a PNG returned as ATTACHED_IMAGE:image/png:<base64>; if that marker is absent, do not claim a screenshot was obtained. Browser/session availability is required.

            The tool talks to the local AntiBrowser engine over its REST API on 127.0.0.1:5390 — one call covers navigation, DOM interaction, script evaluation and screenshots:
            - navigation: url (http/https only, every call re-navigates);
            - interaction: click (CSS selector, runs BEFORE reading);
            - reading: selector (element text) or script (JavaScript expression evaluated in the page), never both;
            - evidence: screenshot=true returns a PNG as ATTACHED_IMAGE:image/png:<base64>;
            - size control: limit bounds returned text for page/selector reads (not the serialized script result, not the image).

            Runtime contract (owner directive 2026-12-03): the engine runs headless and its live picture is streamed into the app's browser mini-window (CHROMECAST), which appears as soon as a session starts. So a screenshot is always available without a visible window — use screenshot=true as evidence and verify what it actually shows instead of describing what you expect to be rendered.

            Emit calls strictly as the JSON tool block below. Do not print tool calls, engine URLs or JSON payloads as plain prose: they render as their own spoiler and anything else in the answer is duplicated markup.

            Example:
            ```tool
            {"name": "browser_fetch", "args": {"url": "https://example.com", "click": "button.details", "selector": "main", "screenshot": "true", "limit": "4000"}}
            ```
            """
        case .webSearch:
            return "query is the internet search text. Returns result titles, URLs and snippets. Use for current information instead of guessing; do not invent sources that are not in the result list."
        case .skill:
            return "Omit name to list installed skill IDs; provide a returned name to read that skill's instructions. This reads installed instructions and does not install or execute a skill automatically."
        case .taskCreate:
            return "content is the new task text; status is optional and uses pending, in_progress or completed. Keep the returned task ID for later updates."
        case .taskList:
            return "No arguments. Returns checklist tasks and IDs for task_update."
        case .taskUpdate:
            return "id identifies an existing task; content and status are optional updates. Read task_list first if the ID or current state is unknown."
        case .askUser:
            return "Ask the user an interactive question: a choice card appears in the chat and the answers return as this tool's result. Pass either {question, options} or a \"questions\" array. Use it instead of plain-text questions when you need a decision."
        }
    }

    /// - Input: инструмент.
    /// - Output: одна короткая строка описания и подсказки.
    /// - What: первое предложение описания и заметки, не длиннее 160 символов;
    ///   для маленькой модели — без схем и повторов (книга, п. 1.7).
    /// - Dependencies: `notes(for:)`.
    package static func compactNote(for tool: WebEmulatedTool) -> String {
        let text = tool.description + ". " + notes(for: tool)
        let first = text.split(separator: ". ").first.map(String.init) ?? text
        let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count <= 160 ? trimmed : String(trimmed.prefix(157)) + "…"
    }
}
