import Foundation

import MyCoderCore
import MyCoderStorage
/// Асинхронные фоновые инструменты исполнителя (owner 2026-12-08):
/// `run_command` с `background=true` стартует задачу и сразу возвращает
/// `id=<uuid>`; `wait_background` ждёт итог; `list_background` показывает
/// задачи этого чата. Несколько задач одного чата живут независимо.
extension ProjectWebToolExecutor {

    /// Проверка принадлежности задачи этому чату: чужую фоновую задачу
    /// ждать/показывать нельзя (executor без сессии видит только свои).
    /// - Input: a background task.
    /// - Output: true when the task may be shown/waited by this executor's chat.
    /// - What: enforces per-chat visibility (legacy session-less tasks stay visible).
    /// - Dependencies: none.
    package func backgroundTaskVisible(_ task: BackgroundCommandTask) -> Bool {
        guard let sessionId else { return true }
        return task.sessionID == nil || task.sessionID == sessionId
    }

    /// Старт фоновой команды без ожидания: возвращает текст с id задачи,
    /// который модель затем отдаёт в wait_background.
    /// - Input: shell command and working directory.
    /// - Output: started text carrying id=<uuid>, or the safety-block result.
    /// - What: runs the safety check, starts the process in BackgroundCommandCenter and returns immediately without awaiting.
    /// - Dependencies: ProjectShellRunner.safetyBlock, BackgroundCommandCenter.
    package func startBackgroundCommand(_ command: String, workingDirectory: String) async -> String {
        if let block = await ProjectShellRunner.safetyBlock(
            command: command,
            workingDirectory: workingDirectory,
            approvedOnDestructiveCard: destructiveCardApproved
        ) {
            return SecretRedactor.redact(BackgroundCommandLogic.renderResult(
                output: block.output,
                exitCode: Int(block.exitCode)
            ))
        }
        guard let id = await startAdmittedShellCommand(command, workingDirectory: workingDirectory) else {
            return capturedExecutionFence?.refuse(.cancelled) ?? ToolCallSkipReason.cancelled.text
        }
        return "background task started id=\(id) — the command runs asynchronously; call wait_background with this id to collect its output and exit code, or list_background to see this chat's tasks. You can continue with other tool calls meanwhile."
    }

    /// Ожидание фоновой задачи. `timeoutSeconds` nil — ждём до штатного
    /// таймаута центра; по истечении возвращаем честный статус running.
    /// - Input: task id and optional timeout seconds.
    /// - Output: rendered output+exit code, still-running status, or error text.
    /// - What: validates existence and chat ownership, then awaits completion (bounded when a timeout is given).
    /// - Dependencies: BackgroundCommandCenter.
    package func waitBackground(id: String, timeoutSeconds: Double?) async -> String {
        let center = services.backgroundCommands
        guard let task = await center.task(id: id) else {
            return "error: no background task with id \(id). Use list_background to see this chat's task ids."
        }
        guard backgroundTaskVisible(task) else {
            return "error: background task \(id) belongs to another chat. Use list_background to see this chat's task ids."
        }
        if let timeoutSeconds, timeoutSeconds > 0 {
            guard let finished = await center.awaitCompletion(id: id, timeoutSeconds: timeoutSeconds) else {
                return "background task \(id) is still running (waited \(Int(timeoutSeconds))s). Call wait_background again later or continue with other work."
            }
            return SecretRedactor.redact(BackgroundCommandLogic.renderResult(output: finished.output, exitCode: finished.exitCode ?? -1))
        }
        let finished = await center.awaitCompletion(id: id)
        return SecretRedactor.redact(BackgroundCommandLogic.renderResult(output: finished.output, exitCode: finished.exitCode ?? -1))
    }

    /// Синхронный путь run_command: старт в фоне + ожидание итога здесь же.
    /// - Input: shell command and working directory.
    /// - Output: rendered output+exit code, or safety-block refusal.
    /// - What: synchronous shell path: safety check, start, await completion in this call.
    /// - Dependencies: ProjectShellRunner.safetyBlock, BackgroundCommandCenter.
    package func runCommandInBackground(_ command: String, workingDirectory: String) async -> String {
        if let block = await ProjectShellRunner.safetyBlock(
            command: command,
            workingDirectory: workingDirectory,
            approvedOnDestructiveCard: destructiveCardApproved
        ) {
            return SecretRedactor.redact(BackgroundCommandLogic.renderResult(
                output: block.output,
                exitCode: Int(block.exitCode)
            ))
        }
        guard let id = await startAdmittedShellCommand(command, workingDirectory: workingDirectory) else {
            return capturedExecutionFence?.refuse(.cancelled) ?? ToolCallSkipReason.cancelled.text
        }
        return await awaitInlineCommand(id: id)
    }

    /// - Input: the actual command after the existing shell safety review.
    /// - Output: original background task ID or a retired scoped refusal.
    /// - What: a reviewed command may not outlive its authority before the actor starts.
    /// - Dependencies: BackgroundCommandCenter, exact delegated dispatch.
    private func startAdmittedShellCommand(_ command: String, workingDirectory: String) async -> String? {
        guard let delegatedDispatch else {
            if let fence = capturedExecutionFence, fence.isOwnerOnly {
                return await services.backgroundCommands.startOwnedLegacyCommand(command,
                    workingDirectory: workingDirectory, sessionID: sessionId, fence: fence)
            }
            return await services.backgroundCommands.start(command: command,
                workingDirectory: workingDirectory, sessionID: sessionId)
        }
        guard delegatedDispatch.risk == .assess, let delegatedCurrent,
              let scope = effectiveProjectSearchScope,
              await delegatedDispatchRefusal() == nil else { return nil }
        return await services.backgroundCommands.startAssessedProjectCommand(command,
            workingDirectory: workingDirectory, sessionID: sessionId, scope: scope, current: delegatedCurrent)
    }

    /// - Input: already allowlisted literal project search.
    /// - Output: the tracked read result or a stale-scope refusal.
    /// - What: fixed binary/argv only; projectless or stale paths never fall back to shell.
    /// - Dependencies: BackgroundCommandCenter.startProjectSearch.
    func runScopedProjectSearch(_ search: ProjectContinuationEvidence.ProjectSearchInvocation) async -> String {
        guard !isProjectless else { return "denied: the original project search scope is no longer active" }
        let id: String?
        if let fence = capturedExecutionFence, fence.isOwnerOnly {
            id = await services.backgroundCommands.startOwnedLegacyProjectSearch(search,
                workingDirectory: projectRoot, sessionID: sessionId, fence: fence)
        } else {
            id = await services.backgroundCommands.startProjectSearch(search,
                workingDirectory: projectRoot, sessionID: sessionId)
        }
        guard let id else { return "denied: the original project search scope is no longer active" }
        return await awaitInlineCommand(id: id)
    }

    /// - Input: a task ID just started for this executor.
    /// - Output: bounded output or the existing detached status.
    /// - What: shares existing inline delivery semantics for shell and fixed find.
    /// - Dependencies: BackgroundCommandCenter and BackgroundCommandLogic.
    private func awaitInlineCommand(id: String) async -> String {
        // Grace (owner 14.12): не завершилась за syncGraceSeconds — НЕ висим
        // до таймаута центра и НЕ убиваем процесс: уводим в фон с текущим
        // выводом, итог придёт фоновой инъекцией между итерациями.
        guard let task = await services.backgroundCommands.awaitCompletion(
            id: id, timeoutSeconds: BackgroundCommandLogic.syncGraceSeconds)
        else {
            let snapshot = await services.backgroundCommands.task(id: id)
            let partial = (snapshot?.output ?? "") + "\n[detached to background id=\(id)]"
            return SecretRedactor.redact(BackgroundCommandLogic.renderResult(output: partial, exitCode: -15))
        }
        // Ctrl+Z (owner 2026-12-12): отмена ожидания НЕ убивает процесс —
        // он уходит в фон и по завершении результат возвращается в основной
        // поток (инъекция фоновых результатов в цикле хода). Явная остановка
        // кнопкой гасит процессы сессии отдельно в stopGeneration.
        if Task.isCancelled {
            return SecretRedactor.redact(BackgroundCommandLogic.renderResult(
                output: task.output + "\n[detached to background id=\(id)]",
                exitCode: -15))
        }
        // Итог уходит модели ответом этого вызова — фоновая инъекция его
        // повторять не должна.
        await services.backgroundCommands.markDeliveredInline(id: id)
        return SecretRedactor.redact(BackgroundCommandLogic.renderResult(output: task.output, exitCode: task.exitCode ?? -1))
    }

    /// id фоновой задачи из стартового текста (`id=<uuid>`); nil — не старт.
    /// - Input: started-task text.
    /// - Output: task id token after id=, or nil.
    /// - What: extracts the id the model uses for wait_background/list correlation.
    /// - Dependencies: none.
    package static func backgroundTaskID(fromStartedText text: String) -> String? {
        guard let range = text.range(of: "id=") else { return nil }
        let rest = text[range.upperBound...]
        let token = rest.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-") }).first
        guard let token, token.count >= 8 else { return nil }
        return String(token)
    }

    /// Задачи фонового терминала этого чата: id, состояние, команда.
    /// - Input: none.
    /// - Output: one line per visible task (id, state, title) or an empty-state sentence.
    /// - What: snapshots the center for this chat and formats task lines.
    /// - Dependencies: BackgroundCommandCenter.snapshot.
    package func listBackgroundTasks() async -> String {
        let tasks = await services.backgroundCommands.snapshot(sessionID: sessionId)
        let mine = tasks.filter(backgroundTaskVisible)
        guard !mine.isEmpty else {
            return "no background tasks in this chat yet. Start one with run_command background=true."
        }
        return mine.map { task in
            let status = task.isCompleted
                ? "finished exit=\(task.exitCode ?? -1)"
                : "running"
            return "id=\(task.id) \(status) :: \(task.displayTitle)"
        }.joined(separator: "\n")
    }
}
