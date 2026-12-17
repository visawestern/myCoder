import Foundation

import MyCoderCore
import MyCoderStorage
/// Real WebToolExecutor that runs the emulated tools against the current
/// project directory (plan Раздел 12 Блок 2 п.16). Used when a web model asks
/// for a tool via the emulated protocol. Path-safety is enforced by the driver
/// (validate) before execution; this executor still resolves inside the root.
/// When an `undoManager` is provided (normal production use), file-modifying
/// tools snapshot + record undo entries and append `request_history` rows, so
/// real tool operations feed the project's undo stack (Раздел 7 п.12-14).
/// `accessLevel` enforces the gate (Раздел 12 п.18): mutating tools follow the
/// edit policy, `run_command` only ever executes at `.fullAccess` and runs as a
/// real bounded shell process against the project directory.
package struct ProjectWebToolExecutor: WebToolExecutor {
    /// Working root of the executor; a project-less chat rebound to a project
    /// updates it (and `isProjectless`) in place so the SAME turn continues.
    package var projectRoot: String
    package let fileManager: FileManager
    package let undoManager: ProjectUndoManager?
    package let sessionId: String?
    /// Номер сообщения модели, во время которого выполняется инструмент:
    /// правки файлов привязываются к нему для точного отката диалога.
    package let messageId: String?
    package let accessLevel: AccessLevel
    /// True when the open chat has no project folder. File-changing tools are
    /// then refused until the user creates a project (see `ProjectlessWriteLogic`).
    package var isProjectless: Bool
    /// Host hook that asks the user to create a project folder. Input is the
    /// suggested folder name; output is the created project root, or nil when
    /// the user declined. Called only for file-changing tools in a projectless
    /// chat, before any write happens.
    package var projectlessWritePrompt: (@MainActor (String) async -> String?)?
    /// Home directory for user-global reads (installed skills). Defaults to
    /// the real home; injectable so skill tests use a temp sandbox.
    package let homeDirectory: URL
    package var bridge: BrowserAutomationBridge?
    package var selectors: WebVendorSelectors?
    /// When true, a successful write/edit of a code file appends the language
    /// server's diagnostics to the tool result. Production turns enable it;
    /// unit tests stay hermetic (no server processes).
    package var automaticDiagnostics = false
    /// Авто-перенаправление plan-режима (owner 2026-12-08): write/edit идут
    /// в виртуальную память чата по обычным путям модели, читать — сначала
    /// виртуальный оверлей. Хост выставляет флаг по AgentMode == .plan;
    /// модели про plan:// знать не нужно.
    package var planWorkspaceRedirect = false
    /// Инъекция fetch-функции для `web_search` (мок ТОЛЬКО в тестах):
    /// принимает URL запроса, возвращает HTML-выдачу. `nil` — реальный
    /// сетевой запрос через `URLSession`.
    package var webSearchFetch: ((URL) async throws -> String)? = nil
    /// DI-шов для тестов: заменяет решение access gate. Дефолт nil — реальный
    /// `WebToolAccessGate.permission` (прод-поведение не меняется).
    package var accessDecision: ((WebToolCall, AccessLevel, String) -> Bool)? = nil
    /// MCP-рантайм для квалифицированных вызовов `mcp__<server>__<tool>`:
    /// по умолчанию общий живой клиент, в тестах подставляется фейк.
    package var mcpRuntime: (any MCPToolCalling)? = LiveMCPRuntime.shared
    /// T2 (ревью 2026-12-13): вызов одобрен пользователем на красной
    /// карточке разрушительной команды — внутренняя модель его не
    /// перепроверяет. Ставится только в `execute(_:userApproved:destructiveCardApproved:)`.
    private(set) var destructiveCardApproved = false
    /// Внешние источники этого хода (книга, п. 8.2); копии исполнителя делят одну запись.
    package var untrustedSources = TurnUntrustedSources()

    /// Whether this call needs an explicit approval card.
    ///
    /// - Input: canonicalized tool call plus the injected test decision.
    /// - Output: true when the call may not run without the user.
    /// - What: delegates to the injected decision in tests, otherwise to the
    ///   real access gate.
    /// - Dependencies: `WebToolAccessGate`.
    private func needsApproval(for call: WebToolCall) -> Bool {
        if let accessDecision { return accessDecision(call, accessLevel, projectRoot) }
        return WebToolAccessGate.permission(for: call, accessLevel: accessLevel, projectRoot: projectRoot, afterExternalRead: untrustedSources.hasExternalRead) == .requireApproval
    }

    package init(projectRoot: String,
         fileManager: FileManager = .default,
         undoManager: ProjectUndoManager? = nil,
         sessionId: String? = nil,
         messageId: String? = nil,
         accessLevel: AccessLevel = .askBeforeChanges,
         isProjectless: Bool = false,
         projectlessWritePrompt: (@MainActor (String) async -> String?)? = nil,
         homeDirectory: URL? = nil) {
        self.projectRoot = projectRoot
        self.fileManager = fileManager
        self.undoManager = undoManager
        self.sessionId = sessionId
        self.messageId = messageId
        self.accessLevel = accessLevel
        self.isProjectless = isProjectless
        self.projectlessWritePrompt = projectlessWritePrompt
        self.homeDirectory = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
    }

    /// Исполнитель с подключённым мостом браузера.
    ///
    /// Direct-модели (локальные и OpenAI-совместимые) исполняют инструменты
    /// на хосте, но исполнитель создавался без моста — и `browser_fetch`
    /// отвечал «requires an active browser session (bridge not available)»
    /// даже при живом движке на 5390 (живой прогон 2026-11-04: mercury-3
    /// получил эту ошибку и ушёл на web_fetch). Мост берётся из общего
    /// менеджера, поэтому профиль и порт те же, что у движка.
    /// Executor with the browser bridge connected.
    ///
    /// - Input: project root, access level, optional session/message IDs,
    ///   projectless flag and browser tab key.
    /// - Output: a configured executor.
    /// - What: attaches the shared anti-browser bridge and automatic
    ///   diagnostics so `browser_fetch` works for direct models.
    /// - Dependencies: `AntiBrowserTabManager`, `ProjectUndoManager`.
    @MainActor
    package static func bridged(projectRoot: String,
                        accessLevel: AccessLevel = .askBeforeChanges,
                        sessionId: String? = nil,
                        messageId: String? = nil,
                        isProjectless: Bool = false,
                        tabKey: String = "tools",
                        planWorkspaceRedirect: Bool = false) -> ProjectWebToolExecutor {
        var executor = ProjectWebToolExecutor(
            projectRoot: projectRoot,
            undoManager: (try? ProjectUndoManager(projectPath: projectRoot)),
            sessionId: sessionId,
            messageId: messageId,
            accessLevel: accessLevel,
            isProjectless: isProjectless
        )
        executor.bridge = AntiBrowserTabManager.shared.bridge(tabKey: tabKey)
        executor.automaticDiagnostics = true
        executor.planWorkspaceRedirect = planWorkspaceRedirect
        return executor
    }

    /// Execute one call when no direct user verdict exists.
    ///
    /// - Input: canonicalized model call.
    /// - Output: tool result text; refusals are returned, never thrown.
    /// - What: applies the host git policy, project rules and projectless
    ///   guard before the access gate, then runs the tool.
    /// - Dependencies: `GitToolPolicy`, `ProjectToolRuleGate`,
    ///   `WebToolAccessGate`.
    package func execute(_ call: WebToolCall) async -> String {
        // Host git policy runs before everything: a guarded action without a
        // direct user verdict, or git through run_command, must never execute
        // or even reach an approval card.
        if let refusal = GitToolPolicy.refusal(call: call, hasDirectUserApproval: false) {
            return refusal
        }
        // Project rules run next: a call the project forbids ("only git
        // commit and git push") must never reach the user as an approval card
        // or execute a side effect.
        if let refusal = ProjectToolRuleGate.refusal(call: call, projectRoot: projectRoot) {
            return refusal
        }
        // The project gate runs before any side effect AND before the access
        // prompt: asking the user to allow a write that cannot legally happen
        // would be noise. A projectless chat must never touch disk.
        if let refusal = await projectlessWriteRefusal(for: call) {
            return refusal
        }
        // The access gate runs before any side effect: a gated tool is never
        // executed, it is reported back to the model as needing approval.
        // NOTE: when the driver already collected an Allow verdict it calls
        // execute(_:userApproved:) — this gate must not fire twice (F4).
        if needsApproval(for: call) {
            return approvalMessage(for: call)
        }
        return await run(call)
    }

    /// Исполнить вызов после ответа пользователя на карточку.
    ///
    /// - Input: вызов; `userApproved` — пользователь разрешил вызов;
    ///   `destructiveCardApproved` — разрешил именно на красной карточке
    ///   разрушительной команды.
    /// - Output: результат инструмента или отказ.
    /// - What: правила проекта и git остаются обязательными; одобрение
    ///   снимает только гейт доступа, а красная карточка — ещё и повторную
    ///   проверку команды внутренней моделью (T2, ревью 2026-12-13).
    /// - Dependencies: `GitToolPolicy`, `ProjectToolRuleGate`, `run`.
    package func execute(_ call: WebToolCall, userApproved: Bool, destructiveCardApproved: Bool) async -> String {
        guard destructiveCardApproved, userApproved else {
            return await execute(call, userApproved: userApproved)
        }
        var approved = self
        approved.destructiveCardApproved = true
        return await approved.execute(call, userApproved: true)
    }

    package func execute(_ call: WebToolCall, userApproved: Bool) async -> String {
        // Direct approval unlocks a guarded git action, never shell git and
        // never a checkout-based file restore. Project rules stay binding.
        if let refusal = GitToolPolicy.refusal(
            call: call, hasDirectUserApproval: userApproved) {
            return refusal
        }
        // An explicit approval covers the access gate, never the project's own
        // rules: "only git commit and push" stays binding even at Full access.
        if let refusal = ProjectToolRuleGate.refusal(call: call, projectRoot: projectRoot) {
            return refusal
        }
        if let refusal = await projectlessWriteRefusal(for: call) {
            return refusal
        }
        if userApproved { return await run(call) }
        if let denial = planModeDenial(for: call) { return denial }
        // Do not re-enter execute(_:) here: it would run the project gate a
        // second time and ask the user twice.
        if needsApproval(for: call) {
            return approvalMessage(for: call)
        }
        return await run(call)
    }

    /// Input: call. Output: raw tool result. What: the tool dispatch without the approval gate (gate: execute(_:) /
    /// the driver's approval flow); `run` adds the untrusted-output wrapper. Dependencies: tool helpers.
    func dispatchTool(_ call: WebToolCall) async -> String {
        if let denial = planModeDenial(for: call) { return denial }
        if let mcpResult = runMCPCallIfApplicable(call) { return mcpResult }
        // Resolve model-specific spellings ("Bash", "git-commit", ...) to the
        // canonical tool AND normalize argument names ("file_path" → "path")
        // BEFORE dispatch, so every wire format executes identically.
        guard let tool = WebEmulatedTool(rawValue: WebToolProtocolEmulator.canonicalToolName(call.name) ?? call.name) else {
            return "error: unknown tool \(call.name)"
        }
        let call = WebToolCall(
            name: tool.rawValue,
            arguments: WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
        )
        if let denial = workerBoundaryDenial(tool: tool, call: call) { return denial }
        recordPlanEvidence(tool: tool, call: call)
        switch tool {
        case .readFile:
            guard let path = call.arguments["path"] else { return "error: missing path" }
            if PlanWorkspacePath.isVirtual(path) {
                return await readVirtualPlanFile(path, arguments: call.arguments)
            }
            if let rel = await virtualFileRelativeIfPresent(for: path) {
                return await readVirtualPlanFile(PlanWorkspacePath.scheme + rel, arguments: call.arguments)
            }
            let url = url(for: path)
            // Image files are NOT text-readable, but web models DO support
            // vision. Instead of the old lying "this model does not support
            // image input", return a typed marker the web driver recognizes
            // and attaches the image to the NEXT chat message so the model
            // actually sees it (audit: false-negative UX bug).
            let ext = url.pathExtension.lowercased()
            let imageExtensions = ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff"]
            if imageExtensions.contains(ext) {
                guard let data = try? Data(contentsOf: url) else {
                    return "error: cannot read \(path)"
                }
                let bounded = data.prefix(8 * 1024 * 1024) // 8 MB safety cap
                let base64 = bounded.base64EncodedString()
                let mime = Self.imageMIME(forExtension: ext)
                return "ATTACHED_IMAGE:\(mime):\(base64)"
            }
            // Claude Code Read parity (live 2026-09-12: the model asked for
            // offset 3× and always got the file head — offset/limit were
            // neither parsed nor honored). 'offset' is the 1-based first
            // line, 'limit' the max line count; absent → legacy whole-file
            // read so existing behavior is untouched.
            let windowed = call.arguments["offset"] != nil || call.arguments["limit"] != nil
            let offset = call.arguments["offset"].flatMap { Int($0.filter(\.isNumber)) } ?? 1
            let limit = call.arguments["limit"].flatMap { Int($0.filter(\.isNumber)) }
            if ext == "svg" {
                // SVG is text — read it as text.
                guard let content = try? String(contentsOf: url, encoding: .utf8) else {
                    return "error: cannot read \(path)"
                }
                if windowed { return Self.windowedRead(content, path: path, offset: offset, limit: limit) }
                return Self.webBoundedRead(content, path: path)
            }
            guard let content = try? String(contentsOf: url, encoding: .utf8) else {
                return "error: cannot read \(path)"
            }
            if windowed { return Self.windowedRead(content, path: path, offset: offset, limit: limit) }
            return Self.webBoundedRead(content, path: path)
        case .writeFile:
            guard let path = call.arguments["path"], let content = call.arguments["content"] else {
                return "error: missing path/content"
            }
            if PlanWorkspacePath.isVirtual(path) {
                return await writeVirtualPlanFile(path, content: content)
            }
            if planWorkspaceRedirect {
                return await writePlanRedirect(path: path, content: content)
            }
            let url = url(for: path)
            if let refusal = FileLengthGuardLogic.refusal(
                action: "write_file", path: path, content: content
            ) {
                return refusal
            }
            do {
                try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try performFileOperation(operation: "write_file", fileURL: url, execute: {
                    try content.write(to: url, atomically: true, encoding: .utf8)
                })
                return await fileWriteResult(path: url.path, displayPath: path, contentCount: content.count)
            } catch { return "error: \(error.localizedDescription)" }
        case .appendFile:
            return await executeAppendFile(call)
        case .editFile:
            guard let path = call.arguments["path"],
                  let oldStr = call.arguments["old"], let newStr = call.arguments["new"] else {
                return "error: missing path/old/new"
            }
            if PlanWorkspacePath.isVirtual(path) {
                return await editVirtualPlanFile(path, old: oldStr, new: newStr)
            }
            if planWorkspaceRedirect {
                return await editPlanRedirect(path: path, old: oldStr, new: newStr)
            }
            let url = url(for: path)
            guard let content = try? String(contentsOf: url, encoding: .utf8) else {
                return "error: cannot read \(path)"
            }
            // Every rejected edit answers with a specific reason instead of
            // writing something the model did not intend (OpenCode parity).
            guard !oldStr.isEmpty else {
                return "error: 'old' is empty — nothing to match in \(path). Read the file and pass the exact text to replace."
            }
            guard oldStr != newStr else {
                return "error: No changes to apply: 'old' and 'new' are identical in \(path). Read the file and re-emit the call with the intended change."
            }
            let occurrences = content.components(separatedBy: oldStr).count - 1
            guard occurrences > 0 else {
                return "error: 'old' text not found in \(path). The file changed or the text differs — read it with read_file and copy the exact current text, including indentation."
            }
            guard occurrences == 1 else {
                return "error: 'old' matches \(occurrences) places in \(path). Include more surrounding context so the replacement targets exactly one place."
            }
            let updated = content.replacingOccurrences(of: oldStr, with: newStr)
            if let refusal = FileLengthGuardLogic.refusal(
                action: "edit_file", path: path, content: updated
            ) {
                return refusal
            }
            do {
                try performFileOperation(operation: "edit_file", fileURL: url, execute: {
                    try updated.write(to: url, atomically: true, encoding: .utf8)
                })
                return await fileEditResult(path: url.path, displayPath: path)
            } catch { return "error: \(error.localizedDescription)" }
        case .listDir:
            let path = call.arguments["path"] ?? "."
            if PlanWorkspacePath.isVirtual(path) {
                return await listVirtualPlan(path)
            }
            if planWorkspaceRedirect, let rel = redirectRelativePath(for: path) {
                let children = await PlanWorkspaceStore.shared.children(
                    sessionID: planWorkspaceSessionID, prefix: rel)
                if !children.isEmpty {
                    if rel.isEmpty {
                        let realEntries = (try? fileManager.contentsOfDirectory(atPath: url(for: path).path)) ?? []
                        return Array(Set(realEntries + children)).sorted().joined(separator: "\n")
                    }
                    return children.joined(separator: "\n")
                }
            }
            let url = url(for: path)
            guard let entries = try? fileManager.contentsOfDirectory(atPath: url.path) else {
                return "error: cannot list \(path)"
            }
            return entries.sorted().joined(separator: "\n")
        case .grep:
            guard let pattern = call.arguments["pattern"] else { return "error: missing pattern" }
            let path = call.arguments["path"] ?? "."
            if PlanWorkspacePath.isVirtual(path) {
                return await grepVirtualPlan(path, pattern: pattern)
            }
            if planWorkspaceRedirect, let rel = redirectRelativePath(for: path),
               !(await PlanWorkspaceStore.shared.list(sessionID: planWorkspaceSessionID, prefix: rel)).isEmpty {
                return await grepVirtualPlan(PlanWorkspacePath.scheme + rel, pattern: pattern)
            }
            let target = url(for: path)
            // Claude Code parity (live 2026-09-12): 'path' may be a FILE —
            // the model passed TZ-Bezdna-v3.md and got "(no matches)"
            // because a file scanned as a directory yields zero files.
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: target.path, isDirectory: &isDir), !isDir.boolValue {
                return grepFile(pattern: pattern, displayPath: path, fileURL: target)
            }
            return grep(pattern: pattern, in: target)
        case .runCommand:
            // E12: at .fullAccess the command actually runs — a bounded real
            // shell process rooted at the project directory, returning stdout +
            // stderr + exit code. At any lower level the gate above already
            // returned the approval message and nothing executed.
            //
            // Фоновый запуск (директива 2026-11-09): команда выполняется
            // отдельным процессом через BackgroundCommandCenter — она не
            // прерывается новой отправкой сообщений, видна в правом
            // сайдбаре, а результат возвращается модели после завершения.
            let cmd = call.arguments["command"] ?? ""
            // Виртуальные файлы существуют только в памяти чата: shell их
            // не видит и запускать нечего — честный отказ вместо ложного
            // "file not found" из настоящего шелла.
            if cmd.contains(PlanWorkspacePath.scheme) {
                return "error: \(PlanModeToolPolicy.virtualExecutionDeniedReason)"
            }
            // Фон решает хост (F4), НО явный background=true модели и
            // shell-`&` в команде уважаются (owner 14.12): раньше флаг
            // игнорировался, и сервер без паттерна висел в синхронном
            // ожидании до таймаута центра без ответа. Серверы/вотчеры
            // уходят в фон всегда; сборки и тесты без флага — синхронно.
            let explicitBackground = WebToolProtocolEmulator.isTruthyFlag(call.arguments["background"])
            if explicitBackground
                || BackgroundCommandLogic.isShellBackgrounded(command: cmd)
                || BackgroundCommandLogic.isBackgroundWorthy(command: cmd) {
                return await startBackgroundCommand(cmd, workingDirectory: projectRoot)
            }
            return await runCommandInBackground(cmd, workingDirectory: projectRoot)
        // Git operations run the real local git directly: the app-level policy
        // (`GitToolPolicy`) is the gate, so a PATH wrapper that forbids free
        // actions such as `git init` cannot break the dedicated tools.
        case .gitStatus:
            return ProjectShellRunner.run(
                command: Self.gitStatusCommand(), workingDirectory: projectRoot).output
        case .gitDiff:
            let staged = WebToolProtocolEmulator.isTruthyFlag(call.arguments["staged"])
            let cmd = Self.gitDiffCommand(staged: staged)
            return ProjectShellRunner.run(command: cmd, workingDirectory: projectRoot).output
        case .gitLog:
            let limit = call.arguments["limit"] ?? "10"
            return ProjectShellRunner.run(command: Self.gitLogCommand(limit: limit), workingDirectory: projectRoot).output
        case .gitBranch:
            if WebToolProtocolEmulator.isTruthyFlag(call.arguments["create"]),
               let branch = call.arguments["branch"],
               let refused = Self.unsafeGitRefArgument(branch, isRemote: false) { return refused }
            return ProjectShellRunner.run(
                command: Self.gitBranchCommand(branch: call.arguments["branch"], create: WebToolProtocolEmulator.isTruthyFlag(call.arguments["create"])),
                workingDirectory: projectRoot).output
        case .gitCheckout:
            guard let branch = call.arguments["branch"] else { return "error: missing branch" }
            if let refused = Self.unsafeGitRefArgument(branch, isRemote: false) { return refused }
            return ProjectShellRunner.run(command: Self.gitCheckoutCommand(branch: branch), workingDirectory: projectRoot).output
        case .gitCommit:
            if let blocked = expectedTaskBlock() { return blocked }
            guard let message = call.arguments["message"] else { return "error: missing message" }
            let addAll = WebToolProtocolEmulator.isTruthyFlag(call.arguments["addAll"])
            return ProjectShellRunner.run(command: Self.gitCommitCommand(message: message, addAll: addAll), workingDirectory: projectRoot).output
        case .gitPush:
            if let blocked = expectedTaskBlock() { return blocked }
            let remote = call.arguments["remote"] ?? "origin"
            let branch = call.arguments["branch"] ?? ""
            if let refused = Self.unsafeGitRefArgument(remote, isRemote: true)
                ?? Self.unsafeGitRefArgument(branch, isRemote: false) { return refused }
            return ProjectShellRunner.run(command: Self.gitRemoteRefCommand("\(Self.gitExecutable) push", remote: remote, branch: branch), workingDirectory: projectRoot).output
        case .gitPull:
            let remote = call.arguments["remote"] ?? "origin"
            let branch = call.arguments["branch"] ?? ""
            if let refused = Self.unsafeGitRefArgument(remote, isRemote: true)
                ?? Self.unsafeGitRefArgument(branch, isRemote: false) { return refused }
            return ProjectShellRunner.run(command: Self.gitRemoteRefCommand("\(Self.gitExecutable) pull", remote: remote, branch: branch), workingDirectory: projectRoot).output
        case .gitInit:
            return ProjectShellRunner.run(command: Self.gitInitCommand(), workingDirectory: projectRoot).output
        // File search & glob
        case .glob:
            let pattern = call.arguments["pattern"] ?? "*"
            let path = call.arguments["path"] ?? "."
            if PlanWorkspacePath.isVirtual(path) {
                return await globVirtualPlan(path, pattern: pattern)
            }
            if planWorkspaceRedirect, let rel = redirectRelativePath(for: path) {
                let virtualHits = await globVirtualPlan(PlanWorkspacePath.scheme + rel, pattern: pattern)
                if virtualHits != "(no matches)", !virtualHits.hasPrefix("error:") {
                    return virtualHits
                }
            }
            return glob(pattern: pattern, in: url(for: path))
        case .codeSearch:
            let query = (call.arguments["query"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return "error: missing query" }
            let requested = call.arguments["limit"].flatMap { Int($0.filter(\.isNumber)) } ?? 8
            let limit = min(max(requested, 1), 20)
            do {
                let hits = try CodeIndexService.search(
                    projectPath: projectRoot,
                    query: query,
                    limit: limit
                )
                return CodeIndexService.renderSearch(query: query, hits: hits)
            } catch {
                return "error: code index failed: \(error.localizedDescription)"
            }
        case .readSymbol:
            let id = (call.arguments["id"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                if !id.isEmpty {
                    return CodeIndexService.renderSymbol(
                        try CodeIndexService.readSymbol(projectPath: projectRoot, id: id)
                    )
                }
                guard let path = call.arguments["path"],
                      let name = call.arguments["name"] else {
                    return "error: missing id (or path + name)"
                }
                let line = call.arguments["line"].flatMap { Int($0.filter(\.isNumber)) }
                return CodeIndexService.renderSymbol(
                    try CodeIndexService.readSymbol(
                        projectPath: projectRoot,
                        path: path,
                        name: name,
                        line: line
                    )
                )
            } catch {
                return "error: \(error.localizedDescription)"
            }
        case .lsp:
            if PlanWorkspacePath.isVirtual(call.arguments["path"] ?? "") {
                return "error: lsp cannot inspect plan:// virtual files — they exist only in this chat's memory, not on disk"
            }
            return await lspToolResult(call: call)
        case .waitBackground:
            guard let id = call.arguments["id"], !id.isEmpty else {
                return "error: missing id (use list_background to see this chat's background task ids)"
            }
            let timeout = call.arguments["timeout_seconds"].flatMap { Double($0.filter { $0.isNumber || $0 == "." }) }
            return await waitBackground(id: id, timeoutSeconds: timeout)
        case .listBackground:
            return await listBackgroundTasks()
        case .todoRead:
            return todoRead()
        case .todoWrite:
            guard let todosJson = call.arguments["todos"] else {
                return "error: missing 'todos' argument (expected JSON array)"
            }
            return todoWrite(todosJson: todosJson)
        case .task:
            // Sub-agent task tool - launch async sub-agent
            return await executeTask(call: call)
        case .webFetch:
            guard let url = call.arguments["url"], !url.isEmpty else {
                return "error: missing url (http/https only)"
            }
            let limit = call.arguments["limit"].flatMap { Int($0.filter(\.isNumber)) }
            return await fetchWebPage(urlString: url, limit: limit)
        case .browserFetch:
            return await fetchBrowserPage(arguments: call.arguments)
        case .webSearch:
            let query = (call.arguments["query"] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return "error: missing query" }
            return await webSearch(query: query)
        case .skill:
            if let name = call.arguments["name"], !name.isEmpty {
                return skillRead(name: name)
            }
            return skillList()
        case .taskCreate:
            guard let content = call.arguments["content"], !content.isEmpty else {
                return "error: missing content"
            }
            return taskCreate(content: content, status: call.arguments["status"])
        case .taskList:
            return todoRead()
        case .taskUpdate:
            guard let id = call.arguments["id"], !id.isEmpty else {
                return "error: missing id"
            }
            return taskUpdate(id: id, content: call.arguments["content"], status: call.arguments["status"])
        case .askUser:
            // Интерактивный вопрос обрабатывается драйверами чата
            // (WebChatDriver / DirectOpenAI) через WebQuestionCenter. Если
            // вызов всё же дошёл до исполнителя (subagent и т.п.), честно
            // сообщаем об этом вместо заглушки.
            return "error: ask_user is handled interactively by the chat host; it cannot run inside this executor."
        }
    }

    // MARK: - Shell-safe git command construction (Round 29 R1)
    //
    // Model-supplied git arguments used to be interpolated raw into a
    // `/bin/zsh -c <command>` invocation, so a crafted commit message like
    // `x" && touch pwned && echo "` escaped the surrounding quotes and ran
    // arbitrary shell beyond what the approved operation implies. Every
    // interpolated value now goes through `shellQuoted`, and numeric options
    // through `sanitizedNumber`.

    /// Injected by the chat panel for API-backed routes: launches the task as
    /// a real sub-agent chat (child session in the database, listed in the
    /// right panel). nil keeps the legacy browser-session path.
    package var subagentLauncher: ((String, String) async -> String)?

    /// Injected by the chat panel: the chat's expected tasks that may still
    /// change files. While any is in flight, commit and push are refused.
    package var expectedTaskGate: (() -> [ExpectedTask])?

    /// When set, this executor belongs to a sub-agent working in an isolated
    /// worktree: every file path and shell command must stay inside it.
    package var workerWorktreeRoot: String?
}
