import Foundation

/// Каталог действий — контракт обнаружения для automation-клиентов.
/// Вынесен из основного файла, чтобы `AppActionRouter.swift` оставался
/// ≤600 строк (требование проекта).
/// Каталог — иммутабельные данные и не трогает `AppState`. Изоляция на main
/// actor создавала неявный hop при чтении из HTTP-роутера (не-main-actor),
/// который под нагрузкой полного прогона блокировал ответ на 120с+.
extension AppActionRouter {
    // MARK: - Catalog

    nonisolated(unsafe) static let catalog: [[String: Any]] = rawCatalog.map { entry in
        var enriched = entry
        let name = entry["name"] as? String ?? ""
        enriched["access"] = AppActionAccessPolicy.level(forAction: name).rawValue
        return enriched
    }

    nonisolated(unsafe) static let rawCatalog: [[String: Any]] = [
        action("app.state", "Return the full UI/state snapshot", []),
        action("app.activate", "Bring the app to the front", []),
        action("app.settings.open", "Open Settings", [param("tab", "string", false, "SettingsTab raw value")]),
        action("app.settings.close", "Close Settings", []),
        action("app.sidebar.toggle", "Show/hide the sidebar", [param("visible", "bool", false, nil)]),
        action("app.terminal.toggle", "Show/hide the terminal panel", [param("visible", "bool", false, nil)]),
        action("app.goal.toggle", "Show/hide the goal/right panel", [param("visible", "bool", false, nil)]),
        action("app.search.toggle", "Show/hide search", [param("visible", "bool", false, nil)]),
        action("app.notifications.toggle", "Show/hide notifications", [param("visible", "bool", false, nil)]),
        action("app.language.set", "Change UI language", [param("language", "string", true, "English|Russian|... or en|ru|es|fr|de|zh|ja|ko|pt|ar")]),
        action("app.agentMode.set", "Change agent mode", [param("mode", "string", true, "Build|Plan|Compose")]),
        action("app.accessLevel.set", "Change permission level", [param("level", "string", true, "Ask before changes|Edit automatically|Full access")]),
        action("app.variant.set", "Change reasoning variant", [param("variant", "string", true, nil)]),
        action("app.flag.set", "Set a boolean app flag", [
            param("name", "string", true, "maxTokens|askBeforeChanges|inputDropdownEnabled"),
            param("value", "bool", true, nil)
        ]),
        action("app.contextMode.set", "Set the context mode (normal|pointContext|orchestrator); point/orchestrator require an assigned internal model", [
            param("mode", "string", true, "normal|pointContext|orchestrator")
        ]),

        action("project.list", "List workspaces", []),
        action("project.state", "Return the selected project state", []),
        action("project.create", "Create/register a project and optionally open the spec wizard", [
            param("name", "string", false, "Defaults to the folder name"),
            param("path", "string", true, "Absolute folder path"),
            param("mode", "string", false, "empty|wizard"),
            param("createDirectory", "bool", false, "Create the folder when missing")
        ]),
        action("project.open", "Open an existing folder as a workspace", [
            param("path", "string", true, nil),
            param("name", "string", false, nil),
            param("createDirectory", "bool", false, nil)
        ]),
        action("project.select", "Select a workspace by id or path", [
            param("id", "string", false, nil),
            param("path", "string", false, nil)
        ]),
        action("project.finder.open", "Reveal a folder in Finder", [param("path", "string", false, "Defaults to the selected workspace")]),
        action("project.creation.begin", "Open the New Project sheet", [param("mode", "string", false, "empty|wizard")]),
        action("project.creation.cancel", "Close the New Project sheet", []),

        action("wizard.state", "Return the spec-wizard draft, turns, revisions and nodes", [param("path", "string", false, nil)]),
        action("wizard.save", "Update the wizard brief/model roles", [
            param("path", "string", false, nil),
            param("goal", "string", false, nil),
            param("stack", "string", false, nil),
            param("constraints", "string", false, nil),
            param("plannerModel", "string", false, nil),
            param("coderModel", "string", false, nil)
        ]),
        action("wizard.interview.start", "Ask the planner for the first interview question", [param("path", "string", false, nil)]),
        action("wizard.answer", "Answer the current planner question", [
            param("path", "string", false, nil),
            param("answer", "string", true, nil)
        ]),
        action("wizard.spec.generate", "Generate a new specification revision", [param("path", "string", false, nil)]),
        action("wizard.spec.edit", "Save an edited specification as a new revision", [
            param("path", "string", false, nil),
            param("markdown", "string", true, nil)
        ]),
        action("wizard.decompose", "Generate the atomic decomposition for the latest revision", [param("path", "string", false, nil)]),
        action("wizard.node.status", "Set a decomposition node status", [
            param("path", "string", false, nil),
            param("nodeId", "string", false, nil),
            param("key", "string", false, nil),
            param("status", "string", true, "pending|running|done|failed|blocked|skipped")
        ]),
        action("wizard.node.start", "Create a coding chat for the next runnable node and queue its prompt", [
            param("path", "string", false, nil),
            param("nodeId", "string", false, nil),
            param("key", "string", false, nil)
        ]),
        action("wizard.node.next", "Return the next runnable node", [param("path", "string", false, nil)]),
        action("wizard.node.linkSession", "Link a chat session to a decomposition node", [
            param("path", "string", false, nil),
            param("nodeId", "string", false, nil),
            param("key", "string", false, nil),
            param("sessionId", "string", false, nil),
            param("state", "string", false, "active|done")
        ]),
        action("wizard.finish", "Finish the wizard (forced or complete)", [
            param("path", "string", false, nil),
            param("forced", "bool", false, nil)
        ]),

        action("session.list", "List chat sessions", []),
        action("session.select", "Select a chat session", [param("id", "string", true, nil)]),
        action("session.new", "Create a standalone chat", [param("title", "string", false, nil)]),
        action("session.rename", "Rename a chat", [param("id", "string", true, nil), param("title", "string", true, nil)]),
        action("session.delete", "Delete a chat", [param("id", "string", true, nil)]),
        action("session.export", "Export a chat transcript as Markdown", [
            param("id", "string", true, nil),
            param("path", "string", false, "Destination .md file; defaults to ~/Downloads")
        ]),
        action("chat.send", "Send a message", [
            param("message", "string", true, nil),
            param("chatId", "string", false, nil),
            param("providerId", "string", false, nil),
            param("modelId", "string", false, nil),
            param("headless", "boolean", false, "Direct API text without interactive tools")
        ]),
        action("chat.stop", "Stop the current generation", [
            param("chatId", "string", false, "Target chat (defaults to the selected chat)")
        ]),
        action("session.draft", "Read the chat composer draft; pass text to replace it (attachments preserved)", [
            param("id", "string", false, "Session id (defaults to the selected chat)"),
            param("text", "string", false, "New draft text; omit to only read")
        ]),
        action("composer.input", "Type into the live composer (GUI automation via built-in API): appends/replaces text and attaches images/files; every call persists the draft", [
            param("text", "string", false, "Text to type"),
            param("mode", "string", false, "append (default) | replace"),
            param("sessionId", "string", false, "Target chat (defaults to the selected chat; selects it first)"),
            param("images", "array", false, "Images: [{base64, mimeType}]"),
            param("files", "array", false, "Files: [{name, type, path}]")
        ]),
        action("terminal.run", "Run a shell command in the workspace and return captured output (catastrophic commands are blocked)", [
            param("command", "string", true, nil),
            param("path", "string", false, "Working directory (defaults to the selected workspace)"),
            param("timeout", "int", false, "Seconds, clamped to 1...600 (default 30)")
        ]),
        action("subagent.spawn", "Spawn a sub-agent chat with a prompt; returns immediately running unless wait=true", [
            param("prompt", "string", true, nil),
            param("description", "string", false, "Defaults to the prompt"),
            param("parentId", "string", false, "Parent chat id (defaults to the selected chat)"),
            param("path", "string", false, "Project root (defaults to the selected workspace)"),
            param("wait", "bool", false, "Wait for the final text instead of returning running")
        ]),
        action("context.compaction.stop", "Stop the running model-switch compaction", []),
        action("context.compaction.rollback", "Roll back the model-switch compaction", []),
        action("context.compaction.retry", "Compact again after a stop, a failure or a rollback", []),
        action("context.compaction.chooseModel", "Switch to a model with a larger context window instead of compacting", [
            param("providerID", "string", true, "Provider of the model to switch to"),
            param("modelID", "string", true, "Model to switch to")
        ]),
        action("toolApproval.resolve", "Allow or deny a pending local tool approval", [
            param("id", "string", true, "Approval id from the app log"),
            param("approved", "bool", true, "true = Allow once, false = Deny")
        ]),
        action("approval.list", "List pending tool approvals awaiting a verdict", []),
        action("question.answer", "Answer the pending user question (plan card)", [
            param("answers", "array", true, "Answers per question: [[String]] option ids/labels")
        ]),

        action("browser.fetch", "Run browser_fetch through the app-owned AntiBrowser engine", [
            param("url", "string", true, "http/https URL"),
            param("selector", "string", false, "CSS selector whose text is returned; mutually exclusive with script"),
            param("script", "string", false, "JavaScript expression; mutually exclusive with selector"),
            param("click", "string", false, "CSS selector to click before reading"),
            param("screenshot", "bool|string", false, "Request a PNG attachment"),
            param("limit", "int|string", false, "Maximum page/selector text characters")
        ]),

        action("provider.list", "List configured providers and models", []),
        action("provider.select", "Select a provider", [param("id", "string", true, nil)]),
        action("model.select", "Select a model", [param("id", "string", true, nil)]),
        action("model.list", "List models for the selected provider", []),
        action("internalModel.list", "List assigned internal (background-work) models", []),
        action("internalModel.add", "Assign an internal model", [
            param("providerId", "string", true, nil),
            param("modelId", "string", true, nil)
        ]),
        action("internalModel.remove", "Unassign an internal model", [
            param("providerId", "string", true, nil),
            param("modelId", "string", true, nil)
        ]),

        action("git.refresh", "Refresh git status for the selected session", []),
        action("git.commit", "Commit all changes", [param("message", "string", true, nil)]),
        action("git.push", "Push the current branch", []),
        action("git.branch.checkout", "Checkout a branch", [param("branch", "string", true, nil)]),
        action("git.pr.create", "Create a pull request for the current branch via gh", [
            param("title", "string", true, nil),
            param("body", "string", false, nil),
            param("path", "string", false, "Workspace path (defaults to the selected workspace)")
        ]),

        action("ui.tree", "Dump the accessibility tree of the key window", [
            param("depth", "int", false, "Default 8"),
            param("limit", "int", false, "Default 1200")
        ]),
        action("ui.click", "Press a button by identifier/title/path/index", [
            param("identifier", "string", false, nil),
            param("title", "string", false, nil),
            param("role", "string", false, "Default AXButton"),
            param("path", "string", false, "Tree path such as 0.2.1"),
            param("index", "int", false, "Index in the flattened tree")
        ]),
        action("ui.mouseMove", "Move the real cursor inside the app to an AX screen point (frame coords from ui.tree) and post mouseMoved", [
            param("x", "number", true, "AX screen x (top-left origin)"),
            param("y", "number", true, "AX screen y (top-left origin)")
        ]),
        action("ui.mouseClick", "Left-click at an AX screen point (cursor warp + HID down/up)", [
            param("x", "number", true, "AX screen x (top-left origin)"),
            param("y", "number", true, "AX screen y (top-left origin)")
        ]),
        action("ui.rightClick", "Right-click at an AX screen point (opens the context menu)", [
            param("x", "number", true, "AX screen x (top-left origin)"),
            param("y", "number", true, "AX screen y (top-left origin)")
        ]),
        action("ui.menu", "List items of currently open menus (e.g. the context menu after ui.rightClick)", []),
        action("ui.menuClick", "Press an item of an open menu by title/identifier/index", [
            param("title", "string", false, nil),
            param("identifier", "string", false, nil),
            param("index", "int", false, "Index among open menu items")
        ]),
        action("ui.invoke", "Press an action button internally (no Accessibility permission)", [
            param("action", "string", true, "Action name from GET /api/actions"),
            param("params", "object", false, "Nested action parameters")
        ]),
        action("remote.server.start", "Enable HTTPS listener for another myCoder (returns its token)", []),
        action("remote.server.stop", "Disable the HTTPS listener", []),
        action("remote.token", "Read this app's remote token (loopback only)", []),
        action("remote.connect", "Connect to another myCoder over HTTPS", [
            param("host", "string", true, "Hostname or IP of the remote myCoder"),
            param("port", "int", false, "Default 8767"),
            param("token", "string", true, "Token from remote.server.start"),
            param("sessionKey", "string", true, "Base64 AES-128 key from remote.server.start")
        ]),
        action("remote.state", "Get (and optionally refresh) the remote app state", [
            param("refresh", "bool", false, "Default true")
        ]),
        action("remote.invoke", "Run any action on the remote myCoder", [
            param("action", "string", true, "Remote action name"),
            param("params", "object", false, "Remote action parameters")
        ]),
        action("remote.screenshot", "Capture the remote app window into the panel", []),
        action("remote.disconnect", "Close the remote connection and clear the snapshot", []),
        action("ui.setValue", "Set the value of a text field by identifier/title/path/index", [
            param("identifier", "string", false, nil),
            param("title", "string", false, nil),
            param("path", "string", false, nil),
            param("index", "int", false, nil),
            param("value", "string", true, nil)
        ]),

        action("goal.state", "Return the ЦЕЛЬ goals state (list + active goal)", []),
        action("goal.list", "List ЦЕЛЬ goals", []),
        action("goal.create", "Create a ЦЕЛЬ goal", [param("title", "string", true, nil)]),
        action("goal.start", "Start the active ЦЕЛЬ goal", []),
        action("goal.pause", "Pause the active ЦЕЛЬ goal", []),
        action("goal.resume", "Resume a paused ЦЕЛЬ goal", []),
        action("goal.delete", "Delete a ЦЕЛЬ goal", [param("index", "int", false, "Defaults to the latest")]),
        action("goal.edit", "Rename the active ЦЕЛЬ goal", [param("title", "string", true, nil)]),
        action("goal.verify", "Run the devil's-advocate verification on the active goal and report whether its plan is really done", [
            param("answer", "string", false, "The model's last assistant answer to check")
        ]),
        action("ui.screenshot", "Capture an app-window screenshot (same as the Скриншоты menu)", [
            param("path", "string", false, "Optional explicit destination .png path"),
            param("inline", "boolean", false, "Return the PNG as base64 instead of saving it"),
            param("frame", "boolean", false, "Include the window frame: title bar, toolbar and tabs")
        ]),
        action("ui.screenshots.list", "List the saved screenshots", []),
        action("chat.rollback", "Roll the chat back to a user request (full undo of files + dialog)", [
            param("messageId", "string", true, "User message id to roll back to"),
            param("chatId", "string", false, "Chat session id (defaults to the selected chat)")
        ]),
        action("ceo.submitTask", "Customer hands a task to the autonomous CEO (produces a spec for approval)", [
            param("task", "string", true, "Customer task text"),
            param("projectPath", "string", false, "Project directory")
        ]),
        action("ceo.state", "Full autonomous CEO state: spec, modules, chats, critiques, evidence", []),
        action("ceo.acceptSpec", "Customer approves the spec; CEO opens one chat per module and starts", []),
        action("ceo.feedback", "Customer feedback to the current module chat", [
            param("text", "string", true, "Feedback text")
        ]),
        action("ceo.pause", "Pause the CEO loop", []),
        action("ceo.resume", "Resume the CEO loop", []),
        action("ceo.stop", "Stop the CEO loop and clear its state", []),
        action("ceo.approval.resolve", "Resolve a pending tool approval without GUI", [
            param("id", "string", true, "Pending approval id"),
            param("approved", "bool", true, "Approve or reject")
        ]),
        action("tabs.open", "Open a project tab in the thin strip", [
            param("id", "string", false, "Project id (defaults to selected project)")
        ]),
        action("tabs.select", "Switch to a project tab", [
            param("id", "string", true, "Project id")
        ]),
        action("tabs.close", "Close a project tab and select its neighbour", [
            param("id", "string", true, "Project id")
        ]),
        action("tabs.newChat", "Open a new chat for a project tab, inheriting the parent's settings", [
            param("id", "string", false, "Project id"),
            param("parentSessionID", "string", false, "Chat whose settings to inherit")
        ]),
        action("tabs.state", "Open/recent project tabs and the selected project", []),
        action("ui.titlebar", "Inspect the window title bar: hidden title, toolbar, open chat tabs", [])
    ]

    /// Строит запись каталога действия.
    ///
    /// - Input: `name`, `description`, `params` — описания параметров.
    /// - Output: словарь `name/description/params`.
    /// - What: простая обёртка для декларативного каталога.
    /// - Dependencies: нет.
    nonisolated private static func action(_ name: String, _ description: String, _ params: [[String: Any]]) -> [String: Any] {
        ["name": name, "description": description, "params": params]
    }

    /// Строит описание параметра действия.
    ///
    /// - Input: `name`, `type`, `required`, `description` (может быть nil).
    /// - Output: словарь параметра.
    /// - What: ключ `description` добавляется только если значение не nil.
    /// - Dependencies: нет.
    nonisolated private static func param(_ name: String, _ type: String, _ required: Bool, _ description: String?) -> [String: Any] {
        var row: [String: Any] = ["name": name, "type": type, "required": required]
        if let description { row["description"] = description }
        return row
    }
}
