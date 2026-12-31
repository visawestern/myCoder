import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Thread-safe accumulation for the independent stdout/stderr readability
/// callbacks. All locking stays in synchronous code, never across an await.
/// Output is capped (F-TRT-4): a verbose command (`yes`, a 10-minute build)
/// previously grew memory without bound for the process lifetime; the tail
/// is dropped with an honest truncation marker, and undecodable bytes
/// become replacement characters instead of losing the whole result.
package final class LockedOutputBuffer: Sendable {

    package init() {}

    /// Буфер и счётчик обрезанного под одним `Mutex` (книга, п. 4.2).
    private struct State: Sendable {
        var buffer = Data()
        var droppedBytes = 0
    }

    private let state = Mutex(State())

    /// Retention cap across both streams (mirrors BoundedProcessRunner).
    package static let maxBytes = 1_000_000

    /// - Input: one output chunk.
    /// - Output: none (mutates the buffer).
    /// - What: appends stdout/stderr bytes from readability callbacks,
    ///   keeping at most `maxBytes` and counting the dropped tail.
    /// - Dependencies: `Mutex`.
    package func append(_ data: Data) {
        state.withLock { state in
            Self.append(data, to: &state)
        }
    }

    /// - Input: none.
    /// - Output: текущий накопленный вывод (без пометки обрезки).
    /// - What: снимок буфера для живого показа в панели (T9).
    /// - Dependencies: `Mutex`.
    package func snapshotText() -> String {
        state.withLock { String(decoding: $0.buffer, as: UTF8.self) }
    }

    /// - Input: leftover stdout and stderr data.
    /// - Output: combined lossy-decoded output string, with a truncation
    ///   marker when bytes were dropped.
    /// - What: appends leftovers under the cap, decodes lossily (invalid
    ///   UTF-8 becomes U+FFFD instead of an empty result), marks truncation.
    /// - Dependencies: `Mutex`.
    package func finish(out: Data, err: Data) -> String {
        state.withLock { state in
            Self.append(out, to: &state)
            Self.append(err, to: &state)
            var text = String(decoding: state.buffer, as: UTF8.self)
            if state.droppedBytes > 0 {
                text += "\n[… вывод обрезан: пропущено \(state.droppedBytes) байт …]"
            }
            return text
        }
    }

    /// - Input: chunk байтов stdout/stderr и состояние.
    /// - Output: none (буфер под Mutex, с капом maxBytes).
    /// - What: добавляет чанк в накопитель, хвост сверх капа считает в droppedBytes.
    /// - Dependencies: `maxBytes`.
    private static func append(_ data: Data, to state: inout State) {
        let room = maxBytes - state.buffer.count
        if data.count <= room {
            state.buffer.append(data)
        } else {
            if room > 0 { state.buffer.append(data.prefix(room)) }
            state.droppedBytes += data.count - max(0, room)
        }
    }
}

/// Фоновый терминал (директива 2026-11-09): команда запускается отдельным
/// процессом, выполняется независимо от хода агента/UI и не прерывается
/// новой отправкой сообщений. Статус доступен сайдбару, а по завершении —
/// результат возвращается ожидающему (цикл агента).
package actor BackgroundCommandCenter {

    /// Сколько ждём фоновую команду, прежде чем принудительно завершить её.
    package static let defaultTimeoutSeconds: TimeInterval = 600

    private var tasks: [String: BackgroundCommandTask] = [:]
    private var timeoutTasks: [String: Task<Void, Never>] = [:]
    private var runningProcesses: [String: Process] = [:]
    // Metadata only: an existing background start can change filesystem
    // state even if it finishes entirely between two read attempts.
    private var readFailureEffectsRevision = UUID()

    /// Один центр на `AppEnvironment` (книга, п. 3.4); тесты создают свой.
    package init() {}

    /// Сколько завершённых задач держим в памяти (F-TRT-4): раньше каждое
    /// завершённое задание с полным выводом копилось весь жизненный цикл.
    private static let maxRetainedFinishedTasks = 50

    /// Запустить команду в фоне. Возвращает id задачи.
    ///
    /// Здесь стоит только быстрая жёсткая защита от катастроф (без сети).
    /// Смысловая проверка внутренней моделью выполняется на входе инструмента
    /// (`ProjectWebToolExecutor.runCommandInBackground`), чтобы не держать
    /// актор фонового терминала на время сетевого вызова.
    /// - Input: команда, рабочий каталог, сессия чата, таймаут в секундах.
    /// - Output: id задачи (блокированные команды завершаются сразу с ошибкой).
    /// - What: старт процесса с дедлайн-убийством по таймауту.
    /// - Dependencies: `DestructiveCommandGuard`, `ProjectShellRunner`, `LockedOutputBuffer`.
    @discardableResult
    package func start(command: String,
               workingDirectory: String,
               sessionID: String? = nil,
               timeoutSeconds: TimeInterval = BackgroundCommandCenter.defaultTimeoutSeconds) -> String {
        startProcess(command: command, workingDirectory: workingDirectory, sessionID: sessionID,
                     timeoutSeconds: timeoutSeconds, search: nil)
    }

    /// - Input: typed find invocation and current executor owner/directory.
    /// - Output: the tracked process ID, or nil if the scope is stale.
    /// - What: never turns a stale or cancelled read into a shell fallback.
    /// - Dependencies: ProjectSearchInvocation.matches and startProcess.
    func startProjectSearch(_ search: ProjectContinuationEvidence.ProjectSearchInvocation,
                            workingDirectory: String, sessionID: String?) -> String? {
        guard !Task.isCancelled,
              search.matches(sessionID: sessionID, workingDirectory: workingDirectory) else { return nil }
        return startProcess(command: search.command, workingDirectory: workingDirectory, sessionID: sessionID,
                            timeoutSeconds: Self.defaultTimeoutSeconds, search: search)
    }

    /// - Input: original command display, owner, deadline and optional typed local read.
    /// - Output: one tracked process ID.
    /// - What: ordinary commands still use the existing shell; exact find uses a fixed binary and argv.
    /// - Dependencies: Process, DestructiveCommandGuard, LockedOutputBuffer.
    private func startProcess(command: String, workingDirectory: String, sessionID: String?,
                              timeoutSeconds: TimeInterval,
                              search: ProjectContinuationEvidence.ProjectSearchInvocation?) -> String {
        readFailureEffectsRevision = UUID()
        let task = BackgroundCommandTask(
            command: command,
            workingDirectory: workingDirectory,
            sessionID: sessionID
        )
        if let reason = DestructiveCommandGuard.blockReason(for: command, projectRoot: workingDirectory) {
            var blocked = task
            blocked.state = .completed
            blocked.output = "error: \(reason)"
            blocked.exitCode = 2
            blocked.finishedAt = Date()
            blocked.outputSettled = true
            tasks[task.id] = blocked
            NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
            return task.id
        }
        tasks[task.id] = task
        let id = task.id
        let process = Process()
        if let search {
            process.executableURL = URL(fileURLWithPath: ProjectContinuationEvidence.ProjectSearchInvocation.executable)
            process.arguments = search.arguments
            process.environment = [:]
            process.standardInput = FileHandle.nullDevice
        } else {
            process.executableURL = URL(fileURLWithPath: ProjectShellRunner.shellPath)
            process.arguments = ["-c", command]
            var environment = ProcessInfo.processInfo.environment
            environment["MYCODER_SSH_ROLLBACK_HELPER"] = Bundle.main.path(
                forResource: "mycoder-ssh-rollback", ofType: "sh")
            process.environment = environment
        }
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
        let suppressError = search?.suppressesStandardError == true
        let appendMarker = search?.appendsEndMarker == true
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !suppressError { accumulator.append(data) }
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        let center = self
        process.terminationHandler = { proc in
            // Чтение остатков пайпов после выхода процесса.
            outputPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            // `readToEnd()` ждал бы EOF, а потомок вроде `server &` держит
            // пайп открытым — обработчик висел бы вечно (аудит 2026-12-11,
            // F17). Забираем только то, что уже лежит в пайпе.
            let leftoverOut = BackgroundCommandCenter.drainAvailable(outputPipe.fileHandleForReading)
            let leftoverErr = BackgroundCommandCenter.drainAvailable(errorPipe.fileHandleForReading)
            let text = accumulator.finish(out: leftoverOut, err: suppressError ? Data() : leftoverErr)
            let lines = text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
            var nonEmpty = lines.filter { !$0.isEmpty }
            let exitCode = Int(proc.terminationStatus)
            if appendMarker, proc.terminationReason == .exit { nonEmpty.append("---END---") }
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
            // Дедлайн (F-TRT-1): раньше timeoutSeconds лишь помечал timedOut
            // ПОСЛЕ естественного выхода — висящий процесс не убивался никогда,
            // и синхронный run_command висел до бесконечности.
            let killer = Task {
                try? await Task.sleep(nanoseconds: UInt64(max(0, timeoutSeconds) * 1_000_000_000))
                await center.terminateForTimeout(id: id)
            }
            timeoutTasks[id] = killer
            // T9 (ревью 2026-12-13): панель узнавала о команде только по
            // завершению, а показывает лишь активные — строка не появлялась
            // вовсе. Сообщаем о старте и раз в секунду отдаём живой вывод.
            NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
            Task {
                while true {
                    try? await Task.sleep(nanoseconds: Self.liveOutputIntervalNanoseconds)
                    let still = await center.updateLiveOutput(id: id, text: accumulator.snapshotText())
                    if !still { break }
                }
            }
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

    /// Как часто панель получает живой вывод идущей команды.
    package static let liveOutputIntervalNanoseconds: UInt64 = 1_000_000_000

    /// - Input: id задачи и текущий накопленный вывод.
    /// - Output: true, пока задача ещё идёт (цикл обновления продолжается).
    /// - What: кладёт живой вывод в задачу и сообщает панели, если он изменился.
    /// - Dependencies: `tasks`.
    package func updateLiveOutput(id: String, text: String) -> Bool {
        guard var task = tasks[id], task.state == .running else { return false }
        if task.liveOutput != text {
            task.liveOutput = text
            tasks[id] = task
            NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
        }
        return true
    }

    /// - Input: читающий конец пайпа.
    /// - Output: все байты, уже лежащие в пайпе (может быть пусто).
    /// - What: переводит дескриптор в неблокирующий режим и читает до
    ///   EAGAIN/EOF, затем закрывает его. Никогда не ждёт писателя.
    /// - Dependencies: fcntl, read (Darwin).
    package static func drainAvailable(_ handle: FileHandle) -> Data {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if count <= 0 { break }
            collected.append(contentsOf: buffer[0..<count])
        }
        try? handle.close()
        return collected
    }

    /// Задача по id (nil — такой задачи нет).
    /// - Input: id задачи.
    /// - Output: снимок задачи или nil.
    /// - What: чтение словаря задач актора.
    /// - Dependencies: none.
    package func task(id: String) -> BackgroundCommandTask? {
        tasks[id]
    }

    /// Ждать завершения задачи и получить её итог.
    /// Ожидание — polling по словарю задач (F-TRT-1/F-TRT-5): старая схема на
    /// continuation игнорировала отмену вызывающего Task (Stop не будил
    /// ожидание), а таймаут-вариант на task group неявно дожидался ребёнка
    /// на неотменяемом continuation до самого конца процесса.
    /// - Input: id задачи.
    /// - Output: завершённая задача; при отмене вызывающего — текущий снимок.
    /// - What: polling-цикл `pollCompletion` без дедлайна.
    /// - Dependencies: `pollCompletion`.
    package func awaitCompletion(id: String) async -> BackgroundCommandTask {
        if let task = await pollCompletion(id: id, deadline: nil, snapshotOnCancel: true) {
            return task
        }
        // Отменённое ожидание несуществующей задачи: синтетический снимок
        // вместо вечного ожидания (старая схема висела в этом случае навсегда).
        var gone = BackgroundCommandTask(id: id, command: "", workingDirectory: "", sessionID: nil)
        gone.state = .terminated
        gone.output = "error: background task vanished"
        gone.exitCode = -1
        gone.finishedAt = Date()
        return gone
    }

    /// Отметить, что итог задачи вернулся модели синхронным ответом.
    ///
    /// - Input: id задачи.
    /// - Output: нет.
    /// - What: такая задача не повторяется фоновой инъекцией в ход.
    /// - Dependencies: `tasks`.
    package func markDeliveredInline(id: String) {
        tasks[id]?.deliveredInline = true
    }

    /// Ждать завершения с таймаутом: nil — задача ещё running по истечении
    /// `timeoutSeconds` (или задачи нет, или ожидание отменено).
    /// Несколько ожидающих на один id поддерживаются (wait_background из
    /// разных ходов): поллинг ничего общего не разделяет.
    /// - Input: id задачи и таймаут ожидания в секундах.
    /// - Output: завершённая задача или nil по дедлайну/отмене.
    /// - What: polling-цикл `pollCompletion` с дедлайном.
    /// - Dependencies: `pollCompletion`.
    package func awaitCompletion(id: String, timeoutSeconds: TimeInterval) async -> BackgroundCommandTask? {
        if let task = tasks[id], task.isCompleted, task.outputSettled {
            return task
        }
        guard tasks[id] != nil else { return nil }
        guard timeoutSeconds > 0 else { return nil }
        return await pollCompletion(
            id: id,
            deadline: Date().addingTimeInterval(timeoutSeconds),
            snapshotOnCancel: false)
    }

    /// Общий цикл ожидания: завершённая задача возвращается сразу; отмена
    /// вызывающего — снимок (snapshotOnCancel) или nil; дедлайн — nil.
    /// Задача, исчезнувшая из словаря после завершения (прунинг), отдаёт
    /// последний виденный снимок.
    /// - Input: id задачи, дедлайн (nil — без дедлайна), политика отмены.
    /// - Output: снимок задачи или nil по дедлайну/отмене без снимка.
    /// - What: поллинг словаря задач с шагом 50 мс.
    /// - Dependencies: none.
    private func pollCompletion(id: String, deadline: Date?, snapshotOnCancel: Bool) async -> BackgroundCommandTask? {
        var lastSeen: BackgroundCommandTask?
        while true {
            if let task = tasks[id] {
                lastSeen = task
                // isCompleted наступает раньше слияния вывода при отмене:
                // ждём outputSettled, иначе wait видит пустой результат.
                if task.isCompleted, task.outputSettled { return task }
            } else if let lastSeen {
                return lastSeen
            }
            if Task.isCancelled {
                return snapshotOnCancel ? lastSeen : nil
            }
            if let deadline, Date() >= deadline {
                return nil
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Все задачи: активные + завершённые (новые сверху).
    ///
    /// С `sessionID` возвращает только команды этого чата и не больше
    /// `limit` последних — так правый терминал остаётся привязанным к чату
    /// и не растёт бесконечно (директива 2026-11-13).
    /// - Input: id чата (nil — все чаты) и лимит строк.
    /// - Output: задачи в порядке «активные, затем завершённые», новые сверху.
    /// - What: полный снимок для инъекции фоновых результатов в чат.
    /// - Dependencies: `BackgroundCommandLogic.visibleTasks`.
    package func snapshot(sessionID: String? = nil,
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

    /// - Input: none.
    /// - Output: metadata-only epoch when no background process/effect is unsettled, otherwise nil.
    /// - What: disables the local missing-path repeat breaker during background activity
    ///   and distinguishes starts that finish between observations. Does not start or inspect command contents.
    /// - Dependencies: existing task/process state.
    package func localReadFailureRevision() -> UUID? {
        guard runningProcesses.isEmpty,
              !tasks.values.contains(where: { !$0.isCompleted || !$0.outputSettled }) else { return nil }
        return readFailureEffectsRevision
    }

    /// - Input: нет.
    /// - Output: все активные задачи всех чатов, новые сверху.
    /// - What: срез для уведомлений и отката.
    /// - Dependencies: `BackgroundCommandLogic.sortedActive`.
    package func activeTasks() -> [BackgroundCommandTask] {
        BackgroundCommandLogic.sortedActive(tasks.values.filter { !$0.isCompleted })
    }

    /// Активные команды одного чата для правой панели «Терминал»: только
    /// они, новые сверху, не больше `limit`. Завершённые строки в панель не
    /// попадают (owner 2026-12-13); `snapshot(sessionID:)` остаётся полным —
    /// он нужен инъекции фоновых результатов в чат.
    /// - Input: id открытого чата и лимит строк.
    /// - Output: только активные задачи этого чата, новые сверху.
    /// - What: снимок для правой панели «Терминал».
    /// - Dependencies: `BackgroundCommandLogic.activeTasks`.
    package func activeSnapshot(sessionID: String?,
                        limit: Int = BackgroundCommandLogic.maxVisibleTasks) -> [BackgroundCommandTask] {
        BackgroundCommandLogic.activeTasks(
            Array(tasks.values),
            sessionID: sessionID,
            limit: limit
        )
    }

    /// Отменить команду: терминируем процесс И закрываем задачу, иначе
    /// агент, который ждёт `awaitCompletion`, зависнет навсегда. Используется
    /// откатом чата, который обязан снять всё активное в этом чате (owner
    /// directive 2026-12-03).
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Отменить команду: терминируем процесс И закрываем задачу, иначе агент, который ждёт `awaitCompletion`, зависнет навсегда. Используется откатом чата, который обязан снять всё активное в этом чате (owner directive 2026-12-03).
    /// - Dependencies: нет
    package func cancel(id: String) {
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        // СНАЧАЛА закрываем задачу, потом убиваем процесс: terminationHandler
        // процессa вызовет `complete`, и без этого он перезаписывает состояние
        // на .completed, а ждущий агент видит обычный результат вместо
        // честной отмены.
        if !markTerminated(id: id, reason: "[отменено]") {
            runningProcesses[id]?.terminate()
            runningProcesses.removeValue(forKey: id)
        }
    }

    /// Дедлайн из `start` (F-TRT-1): помечает задачу таймаутом и убивает процесс.
    /// - Input: id задачи.
    /// - Output: none.
    /// - What: завершает задачу с причиной «таймаут» по истечении дедлайна.
    /// - Dependencies: `markTerminated`.
    private func terminateForTimeout(id: String) {
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        _ = markTerminated(id: id, reason: "[таймаут]")
    }

    /// Переводит running-задачу в terminated с честной причиной и убивает
    /// процесс. Возвращает false, если задачи нет или она уже завершена.
    /// - Input: id задачи и причина терминации для вывода.
    /// - Output: true, если задача переведена в terminated.
    /// - What: общая механика cancel/таймаута: состояние, маркер, terminate.
    /// - Dependencies: none.
    private func markTerminated(id: String, reason: String) -> Bool {
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        guard var task = tasks[id], !task.isCompleted else { return false }
        task.state = .terminated
        task.exitCode = -15
        task.finishedAt = Date()
        task.output += "\n\(reason)"
        tasks[id] = task
        runningProcesses[id]?.terminate()
        runningProcesses.removeValue(forKey: id)
        NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
        return true
    }

    /// Гасит все running-процессы сессии (явная остановка хода, не detach).
    /// - Input: id сессии чата.
    /// - Output: none.
    /// - What: помечает terminated и убивает процессы этой сессии;
    ///   задачи других чатов не трогает.
    /// - Dependencies: `markTerminated`.
    package func terminateRunningTasks(sessionID: String) {
        guard !sessionID.isEmpty else { return }
        for task in tasks.values where task.sessionID == sessionID && !task.isCompleted {
            _ = markTerminated(id: task.id, reason: "[остановлено]")
        }
    }

    /// Remove a completed task from the right-panel list. A running command
    /// cannot be removed: its agent turn is still awaiting the result, so
    /// removing it would strand `awaitCompletion` forever. Returns whether a
    /// task was actually removed.
    @discardableResult
    /// - Input: `id` — String
    /// - Output: Bool
    /// - What: Remove a completed task from the right-panel list. A running command cannot be removed: its agent turn is still awaiting the result, so removing it would strand `awaitCompletion` forever. Returns whether a task was actually removed.
    /// - Dependencies: `NotificationCenter.default`
    package func remove(id: String) -> Bool {
        guard let task = tasks[id], task.isCompleted else { return false }
        tasks.removeValue(forKey: id)
        NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
        return true
    }

    /// - Input: id задачи, вывод, код выхода, флаг таймаута.
    /// - Output: нет.
    /// - What: завершает задачу, сохраняя отмену и подмешивая вывод перед маркером причины.
    /// - Dependencies: `tasks`.
    private func complete(id: String, output: String, exitCode: Int, timedOut: Bool) {
        guard var task = tasks[id] else { return }
        // Отменённая задача остаётся отменённой: terminationHandler процесса
        // приходит после `cancel`, и перезапись стёрла бы честную отмену.
        // Но вывод процесса при этом не теряем: подмешиваем его перед маркером
        // причины, уже стоящим в output (F-TRT-1: таймаут длинной сборки иначе
        // оставлял бы пустой результат).
        guard task.state == .running else {
            if task.state == .terminated, !output.isEmpty {
                task.liveOutput = ""
                let marker = task.output.hasPrefix("\n") ? String(task.output.dropFirst()) : task.output
                task.output = marker.isEmpty ? output : output + "\n" + marker
                task.outputSettled = true
                tasks[id] = task
            } else if task.state == .terminated {
                task.outputSettled = true
                tasks[id] = task
            }
            return
        }
        task.state = timedOut ? .terminated : .completed
        task.output = output
        task.outputSettled = true
        task.liveOutput = ""
        task.exitCode = exitCode
        task.finishedAt = Date()
        tasks[id] = task
        runningProcesses.removeValue(forKey: id)
        timeoutTasks[id]?.cancel()
        timeoutTasks.removeValue(forKey: id)
        pruneFinishedTasks()
        NotificationCenter.default.post(name: .backgroundCommandChanged, object: nil)
        SidebarAttentionNotification.post()
    }

    /// Держит не более `maxRetainedFinishedTasks` завершённых задач —
    /// новейшие по finishedAt (F-TRT-4).
    /// - Input: none.
    /// - Output: none (удаляет старейшие завершённые из словаря).
    /// - What: прунинг памяти завершённых задач.
    /// - Dependencies: none.
    private func pruneFinishedTasks() {
        let finished = tasks.values
            .filter(\.isCompleted)
            .sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
        for stale in finished.dropFirst(Self.maxRetainedFinishedTasks) {
            tasks.removeValue(forKey: stale.id)
        }
    }
}

extension Notification.Name {
    package static let backgroundCommandChanged = Notification.Name("myCoderBackgroundCommandChanged")
}
