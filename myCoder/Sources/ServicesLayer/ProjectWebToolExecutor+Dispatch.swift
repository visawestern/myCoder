import Foundation

import MyCoderCore
import MyCoderStorage

extension ProjectWebToolExecutor {
    /// Input: admitted call and optional host attachment receipt. Output: raw tool result.
    /// What: dispatch without the approval gate; report a physical attachment only after final owner checks.
    /// Dependencies: tool helpers; `run` adds the untrusted-output wrapper.
    func dispatchTool(_ call: WebToolCall, didProduceAttachment: () -> Void = {}) async -> String {
        if let denial = planModeDenial(for: call) { return denial }
        if let fence = capturedExecutionFence {
            switch await fence.resolveForDispatch(call, runtime: mcpRuntime) {
            case .denied(let reason): return fence.refuse(.denied(reason))
            case .cancelled: return fence.refuse(.cancelled)
            case .mcp(let binding): return runCapturedMCPCall(call, binding: binding, fence: fence)
            case .legacyRoute:
                // Owner-only fencing does not invent a new advertised tool contract.
                if let mcpResult = runMCPCallIfApplicable(call) { return mcpResult }
            case .builtIn:
                // Never try a forgiving MCP name lookup after selecting a built-in route.
                break
            }
        } else if let mcpResult = runMCPCallIfApplicable(call) {
            return mcpResult
        }
        // Resolve model-specific spellings ("Bash", "git-commit", ...) to the
        // canonical tool AND normalize argument names ("file_path" → "path")
        // BEFORE dispatch, so every wire format executes identically.
        guard let tool = WebEmulatedTool(rawValue: WebToolProtocolEmulator.canonicalToolName(call.name) ?? call.name) else {
            return "error: unknown tool \(call.name)"
        }
        let originalCall = call
        let call = WebToolCall(
            name: tool.rawValue,
            arguments: WebToolProtocolEmulator.normalizedArguments(for: tool, from: call.arguments)
        )
        if let denial = workerBoundaryDenial(tool: tool, call: call) { return denial }
        if let refusal = await delegatedDispatchRefusal() { return refusal }
        if let refusal = await legacyPhysicalOwnerRefusal() { return refusal }
        let ledger = services.evidence
        let windows = ledger.windows(sessionID: evidenceKey) + ledger.windows(sessionID: planEvidenceKey)
        var capturedImage = false
        var producedAttachment = false
        let result: String
        if let search = ProjectContinuationEvidence.projectSearchInvocation(
            originalCall, scope: projectSearchScope, workingDirectory: projectRoot) {
            result = await runScopedProjectSearch(search)
        } else if let probe = ProjectContinuationEvidence.runtimeProbe(
            originalCall, scope: projectSearchScope, workingDirectory: projectRoot) {
            guard effectiveProjectSearchScope != nil else { return "denied: stale runtime probe scope" }
            // Runtime metadata is not evidence that a plan action, build or test
            // was executed. Never feed it to the generic run_command ledger.
            return await probe.run(projectRoot: projectRoot, metadata: runtimeProbeMetadata)
        } else {
            result = await performTool(tool, call: call) {
                producedAttachment = true
                // Preserve the separate browser screenshot proof used by the plan ledger.
                capturedImage = tool == .browserFetch
            }
        }
        if tool == .browserFetch, let refusal = await browserSubstepRefusal() { return refusal }
        if let refusal = await legacyPhysicalOwnerRefusal() { return refusal }
        await recordPlanEvidence(windows: windows, tool: tool, call: call,
                                 result: result, screenshot: capturedImage)
        // A late console await must not publish a result for a retired owner.
        if tool == .browserFetch, let refusal = await browserSubstepRefusal() { return refusal }
        if let refusal = await legacyPhysicalOwnerRefusal() { return refusal }
        if producedAttachment { didProduceAttachment() }
        return result
    }

    /// - Input: the already-admitted optional legacy owner fence.
    /// - Output: cancellation only when this legacy physical owner expired.
    /// - What: leave unrelated and captured-membership tool paths unchanged.
    /// - Dependencies: CapturedToolExecutionFence.currentSubstepRefusal.
    func legacyPhysicalOwnerRefusal() async -> String? {
        guard let fence = capturedExecutionFence, fence.isOwnerOnly else { return nil }
        return await fence.currentSubstepRefusal()
    }

    /// - Input: нормализованный вызов и подтверждение от браузерного моста.
    /// - Output: фактический результат инструмента.
    /// - What: разделяет выполнение и учёт только успешных действий.
    /// - Dependencies: обработчики ProjectWebToolExecutor.
    private func performTool(_ tool: WebEmulatedTool, call: WebToolCall,
                             didProduceAttachment: () -> Void) async -> String {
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
                didProduceAttachment()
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
            // Both SVG and other text use the same actual UTF-8 read.
            do {
                let content = try String(contentsOf: url, encoding: .utf8)
                let result = windowed ? Self.windowedReadOutcome(content, path: path, offset: offset, limit: limit)
                    : .success(Self.webBoundedRead(content, path: path))
                return recordPhysicalTextRead(result, call: call, actualURL: url)
            } catch {
                return recordPhysicalLocalReadFailure("error: cannot read \(path)", tool: tool, call: call,
                                                      actualURL: url, error: error)
            }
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
                action: "write_file", path: path, content: content, singleFile: singleFileDeliverable
            ) {
                return refusal
            }
            do {
                if creatingFirstProjectFile {
                    guard try await writeSelectedFirstProjectFile(url, content: content) else {
                        return "error: project folder selection expired before the write"
                    }
                } else {
                    if let attributes = try? fileManager.attributesOfItem(atPath: url.path),
                       attributes[.type] as? FileAttributeType == .typeRegular,
                       (attributes[.size] as? NSNumber)?.uint64Value == UInt64(content.utf8.count),
                       try Data(contentsOf: url).elementsEqual(content.utf8) {
                        return "error: write_file changed nothing. Verify the existing file or proceed to the next task."
                    }
                    try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try performFileOperation(operation: "write_file", fileURL: url, writtenUTF8: content)
                }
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
                action: "edit_file", path: path, content: updated, singleFile: singleFileDeliverable
            ) {
                return refusal
            }
            do {
                try performFileOperation(operation: "edit_file", fileURL: url, writtenUTF8: updated)
                return await fileEditResult(path: url.path, displayPath: path)
            } catch { return "error: \(error.localizedDescription)" }
        case .listDir:
            let path = call.arguments["path"] ?? "."
            if PlanWorkspacePath.isVirtual(path) {
                return await listVirtualPlan(path)
            }
            if planWorkspaceRedirect, let rel = redirectRelativePath(for: path) {
                let children = await services.planWorkspaces.children(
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
            do {
                let entries = try fileManager.contentsOfDirectory(atPath: url.path)
                return recordPhysicalLocalRead(entries.sorted().joined(separator: "\n"),
                                               tool: tool, call: call, actualURL: url)
            } catch {
                // Only a host-observed missing path may record this diagnostic.
                // A permission/I/O error, actual quoted filename, or provider text is not evidence.
                let failure = error as NSError
                let underlying = failure.userInfo[NSUnderlyingErrorKey] as? NSError
                let missing = failure.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(failure.code)
                let posixMissing = [failure, underlying].compactMap { $0 }.contains {
                    $0.domain == NSPOSIXErrorDomain && $0.code == Int(POSIXErrorCode.ENOENT.rawValue)
                }
                if ToolCallRepeatCache.hasQuotedAbsolutePathShape(path), missing || posixMissing,
                   !projectRoot.isEmpty, WebToolProtocolEmulator.isPathInsideRoot(path, root: projectRoot) {
                    repeatReadEvidence?(.missingQuotedListPath)
                }
                let explanation = "error: cannot list \(path)"
                // Keep the exact existing quote feedback in the observed result.
                // The typed host observation does not authorize an alternate path.
                let result = ToolCallRepeatCache.hasQuotedAbsolutePathShape(path)
                    ? explanation + "\nThe supplied path value contains literal surrounding quotes. If they were only syntax, remove them from the value; keep them if part of the intended filename. No alternate path was attempted."
                    : explanation
                return recordPhysicalLocalReadFailure(result, tool: tool, call: call, actualURL: url, error: error)
            }
        case .grep:
            guard let pattern = call.arguments["pattern"] else { return "error: missing pattern" }
            let path = call.arguments["path"] ?? "."
            if PlanWorkspacePath.isVirtual(path) {
                return await grepVirtualPlan(path, pattern: pattern)
            }
            if planWorkspaceRedirect, let rel = redirectRelativePath(for: path),
               !(await services.planWorkspaces.list(sessionID: planWorkspaceSessionID, prefix: rel)).isEmpty {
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
            return await fetchBrowserPage(arguments: call.arguments, didCaptureImage: didProduceAttachment)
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

}
