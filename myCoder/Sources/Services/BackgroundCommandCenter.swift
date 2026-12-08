import Foundation

/// Thread-safe accumulation for the independent stdout/stderr readability
/// callbacks. All locking stays in synchronous code, never across an await.
final class LockedOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    /// - Input: one output chunk.
    /// - Output: none (mutates the buffer).
    /// - What: appends stdout/stderr bytes under lock from readability callbacks.
    /// - Dependencies: NSLock.
    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
    }

    /// - Input: leftover stdout and stderr data.
    /// - Output: combined decoded output string.
    /// - What: appends leftovers to the accumulated buffer and decodes once.
    /// - Dependencies: NSLock.
    func finish(out: Data, err: Data) -> String {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(out)
        buffer.append(err)
        return String(data: buffer, encoding: .utf8) ?? ""
    }
}

/// Фоновый терминал (директива 2026-11-09): команда запускается отдельным
/// процессом, выполняется независимо от хода агента/UI и не прерывается
/// новой отправкой сообщений. Статус доступен сайдбару, а по завершении —
/// результат возвращается ожидающему (цикл агента).
actor BackgroundCommandCenter {

    static let shared = BackgroundCommandCenter()

    /// Сколько ждём фоновую команду, прежде чем принудительно завершить её.
    static let defaultTimeoutSeconds: TimeInterval = 600

    private var tasks: [String: BackgroundCommandTask] = [:]
    private var continuations: [String: [CheckedContinuation<BackgroundCommandTask, Never>]] = [:]
    private var runningProcesses: [String: Process] = [:]

    private init() {}

    /// Запустить команду в фоне. Возвращает id задачи.
    ///
    /// Здесь стоит только быстрая жёсткая защита от катастроф (без сети).
    /// Смысловая проверка внутренней моделью выполняется на входе инструмента
    /// (`ProjectWebToolExecutor.runCommandInBackground`), чтобы не держать
    /// актор фонового терминала на время сетевого вызова.
    @discardableResult
    func start(command: String,
               workingDirectory: String,
               sessionID: String? = nil,
               timeoutSeconds: TimeInterval = BackgroundCommandCenter.defaultTimeoutSeconds) -> String {
        let task = BackgroundCommandTask(
            command: command,
            workingDirectory: workingDirectory,
            sessionID: sessionID
        )
        if let reason = DestructiveCommandGuard.blockReason(for: command) {
            var blocked = task
            blocked.state = .completed
            blocked.output = "error: \(reason)"
            blocked.exitCode = 2
            blocked.finishedAt = Date()
            tasks[task.id] = blocked
            NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
            return task.id
        }
        tasks[task.id] = task
        let id = task.id
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ProjectShellRunner.shellPath)
        process.arguments = ["-c", command]
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)

        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        runningProcesses[id] = process

        let accumulator = LockedOutputBuffer()
        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            accumulator.append(handle.availableData)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            accumulator.append(handle.availableData)
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let center = BackgroundCommandCenter.shared
        process.terminationHandler = { proc in
            // Чтение остатков пайпов после выхода процесса.
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            let leftoverOut = (try? outputPipe.fileHandleForReading.readToEnd()) ?? Data()
            let leftoverErr = (try? errorPipe.fileHandleForReading.readToEnd()) ?? Data()
            let text = accumulator.finish(out: leftoverOut, err: leftoverErr)
            let lines = text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
            var nonEmpty = lines.filter { !$0.isEmpty }
            let exitCode = Int(proc.terminationStatus)
            if exitCode != 0 {
                nonEmpty.append("(exit \(exitCode))")
            }
            Task {
                await center.complete(
                    id: id,
                    output: nonEmpty.joined(separator: "\n"),
                    exitCode: exitCode,
                    timedOut: Date() > deadline
                )
            }
        }

        do {
            try process.run()
        } catch {
            Task {
                await center.complete(
                    id: id,
                    output: "error: failed to launch: \(error.localizedDescription)",
                    exitCode: -1,
                    timedOut: false
                )
            }
        }
        return id
    }

    /// Задача по id (nil — такой задачи нет).
    func task(id: String) -> BackgroundCommandTask? {
        tasks[id]
    }

    /// Ждать завершения задачи и получить её итог.
    func awaitCompletion(id: String) async -> BackgroundCommandTask {
        if let task = tasks[id], task.isCompleted {
            return task
        }
        return await withCheckedContinuation { continuation in
            continuations[id, default: []].append(continuation)
        }
    }

    /// Ждать завершения с таймаутом: nil — задача ещё running по истечении
    /// `timeoutSeconds` (или задачи нет). Несколько ожидающих на один id
    /// поддерживаются (wait_background из разных ходов).
    func awaitCompletion(id: String, timeoutSeconds: TimeInterval) async -> BackgroundCommandTask? {
        if let task = tasks[id], task.isCompleted {
            return task
        }
        guard tasks[id] != nil else { return nil }
        guard timeoutSeconds > 0 else { return nil }
        return await withTaskGroup(of: BackgroundCommandTask?.self) { group in
            group.addTask { await self.awaitCompletion(id: id) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Все задачи: активные + завершённые (новые сверху).
    ///
    /// С `sessionID` возвращает только команды этого чата и не больше
    /// `limit` последних — так правый терминал остаётся привязанным к чату
    /// и не растёт бесконечно (директива 2026-11-13).
    func snapshot(sessionID: String? = nil,
                  limit: Int = BackgroundCommandLogic.maxVisibleTasks) -> [BackgroundCommandTask] {
        if let sessionID {
            return BackgroundCommandLogic.visibleTasks(
                Array(tasks.values),
                sessionID: sessionID,
                limit: limit
            )
        }
        let all = Array(tasks.values)
        let active = BackgroundCommandLogic.sortedActive(all.filter { !$0.isCompleted })
        let finished = BackgroundCommandLogic.sortedFinished(all.filter(\.isCompleted))
        return active + finished
    }

    func activeTasks() -> [BackgroundCommandTask] {
        BackgroundCommandLogic.sortedActive(tasks.values.filter { !$0.isCompleted })
    }

    /// Отменить команду: терминируем процесс И закрываем задачу, иначе
    /// агент, который ждёт `awaitCompletion`, зависнет навсегда. Используется
    /// откатом чата, который обязан снять всё активное в этом чате (owner
    /// directive 2026-12-03).
    func cancel(id: String) {
        // СНАЧАЛА закрываем задачу, потом убиваем процесс: terminationHandler
        // процессa вызовет `complete`, и без этого он перезаписывает состояние
        // на .completed, а ждущий агент видит обычный результат вместо
        // честной отмены.
        guard var task = tasks[id], !task.isCompleted else {
            runningProcesses[id]?.terminate()
            runningProcesses.removeValue(forKey: id)
            return
        }
        task.state = .terminated
        task.exitCode = -15
        task.finishedAt = Date()
        task.output += "\n[отменено]"
        tasks[id] = task
        if let waiting = continuations.removeValue(forKey: id) {
            for continuation in waiting {
                continuation.resume(returning: task)
            }
        }
        runningProcesses[id]?.terminate()
        runningProcesses.removeValue(forKey: id)
        NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
    }

    /// Remove a completed task from the right-panel list. A running command
    /// cannot be removed: its agent turn is still awaiting the result, so
    /// removing it would strand `awaitCompletion` forever. Returns whether a
    /// task was actually removed.
    @discardableResult
    func remove(id: String) -> Bool {
        guard let task = tasks[id], task.isCompleted else { return false }
        tasks.removeValue(forKey: id)
        NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
        return true
    }

    private func complete(id: String, output: String, exitCode: Int, timedOut: Bool) {
        guard var task = tasks[id] else { return }
        // Отменённая задача остаётся отменённой: terminationHandler процесса
        // приходит после `cancel`, и перезапись стёрла бы честную отмену.
        guard task.state == .running else { return }
        task.state = timedOut ? .terminated : .completed
        task.output = output
        task.exitCode = exitCode
        task.finishedAt = Date()
        tasks[id] = task
        runningProcesses.removeValue(forKey: id)
        if let waiting = continuations.removeValue(forKey: id) {
            for continuation in waiting {
                continuation.resume(returning: task)
            }
        }
        NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
        SidebarAttentionNotification.post()
    }
}

extension Notification.Name {
    static let backgroundCommandChanged = Notification.Name("myCoderBackgroundCommandChanged")
}
