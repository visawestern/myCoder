import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Асинхронные инструменты (owner 2026-12-08): `run_command` с
/// `background=true` стартует и сразу возвращает id; `wait_background`
/// ждёт результат; `list_background` показывает задачи чата. Параллельный
/// батч: независимые вызовы одного ответа исполняются конкурентно.
@MainActor
@Suite("Async tools — background/wait/list и параллельный батч")
struct BackgroundToolAsyncTests {

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-bgtool-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeExecutor(root: URL, session: String) -> ProjectWebToolExecutor {
        ProjectWebToolExecutor(projectRoot: root.path, sessionId: session, accessLevel: .fullAccess)
    }

    private func extractBackgroundID(_ text: String) -> String? {
        // Результат старта обязан нести `id=<uuid>`, иначе модели нечего ждать.
        guard let range = text.range(of: "id=") else { return nil }
        let rest = text[range.upperBound...]
        let token = rest.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-") }).first
        return token.map(String.init)
    }

    @Test("Короткая команда с явным background=true уходит в фон с id, wait забирает итог")
    func shortBackgroundFlagRunsSynchronously() async throws {
        // Owner 14.12: явный background=true модели уважаем всегда — раньше
        // хост его игнорировал, и сервер без паттерна висел в синхронном
        // ожидании. Итог забирается wait_background по id из стартового текста.
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-bg-1")
        let result = await exec.execute(WebToolCall(
            name: "run_command",
            arguments: ["command": "echo bg-hello", "background": "true"]))
        #expect(result.contains("background task started"), "явный флаг должен уводить в фон: \(result)")
        guard let id = extractBackgroundID(result) else {
            Issue.record("background старты должны дать разные id: \(result)")
            return
        }
        let waited = await exec.execute(WebToolCall(
            name: "wait_background", arguments: ["id": id]))
        #expect(waited.contains("bg-hello"), "wait_background отдаёт вывод: \(waited)")
        #expect(waited.contains("exit 0"))
    }

    @Test("Долгоживущая команда с background=true стартует с id, wait_background забирает итог")
    func longRunningBackgroundStartWaitRoundtrip() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-bg-long")
        let started = await exec.execute(WebToolCall(
            name: "run_command",
            arguments: ["command": "echo bg-hello; tail -f /dev/null", "background": "true"]))
        #expect(started.contains("background task started"), "старт должен честно говорить про фон: \(started)")
        let id = extractBackgroundID(started)
        #expect(id != nil)
        guard let id else { return }
        // Дождаться вывода дочернего процесса до отмены, включая медленный старт shell.
        let center = exec.services.backgroundCommands
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            guard let task = await center.task(id: id),
                  !task.isCompleted, !task.liveOutput.contains("bg-hello") else { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        await center.cancel(id: id)
        let waited = await exec.execute(WebToolCall(
            name: "wait_background", arguments: ["id": id]))
        #expect(waited.contains("bg-hello"), "wait_background должен вернуть вывод: \(waited)")
        #expect(waited.contains("отменено"), "после cancel задача завершена отменой: \(waited)")
    }

    @Test("commit gate applies by default without injection (F-MD-6)")
    func commitGateDefaultOn() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = "chat-gate-\(UUID().uuidString)"
        let exec = makeExecutor(root: root, session: session)
        let task = ExpectedTask(sessionID: session, text: "fix file", status: .runningParallel)
        DatabaseBridge.shared.insertExpectedTask(task)
        defer {
            var done = task
            done.status = .done
            DatabaseBridge.shared.updateExpectedTask(done)
        }

        let result = await exec.execute(WebToolCall(
            name: "git_commit", arguments: ["message": "x", "addAll": "true"]))
        #expect(result.contains("commit/push blocked"), "результат: \(result)")
    }

    @Test("wait_background с неизвестным id — честная ошибка, не зависание")
    func waitUnknownIDErrors() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-bg-2")
        let waited = await exec.execute(WebToolCall(
            name: "wait_background", arguments: ["id": "no-such-task-id"]))
        #expect(waited.contains("error"))
    }

    @Test("deadline kills a hanging command instead of labelling it after exit (F-TRT-1)")
    func deadlineKillsHangingCommand() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BackgroundCommandCenter()
        let id = await center.start(
            command: "sleep 600", workingDirectory: root.path,
            sessionID: "chat-deadline", timeoutSeconds: 0.3)
        let finished = await center.awaitCompletion(id: id)
        // Поведенческий ассерт без wall-clock: естественное завершение sleep
        // дало бы completed/exit 0 без маркера; убийца по дедлайну — terminated + маркер.
        #expect(finished.state == .terminated)
        #expect(finished.output.contains("таймаут"))
    }

    // T9 (ревью 2026-12-13): панель «Терминал» показывает только идущие
    // команды, но вывод появлялся лишь после завершения.
    @Test("running command exposes live output to the terminal panel (T9)")
    func runningCommandHasLiveOutput() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BackgroundCommandCenter()
        let id = await center.start(
            command: "echo live-line; sleep 600", workingDirectory: root.path, sessionID: "chat-live")
        var seen = ""
        for _ in 0..<50 where !seen.contains("live-line") {
            try await Task.sleep(nanoseconds: 100_000_000)
            seen = await center.task(id: id)?.visibleOutput ?? ""
        }
        #expect(seen.contains("live-line"))
        #expect(await center.task(id: id)?.isCompleted == false)
        await center.cancel(id: id)
    }

    @Test("bounded wait returns nil at its deadline, not at process end (F-TRT-5)")
    func boundedWaitHonoursDeadline() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BackgroundCommandCenter()
        let id = await center.start(
            command: "sleep 600", workingDirectory: root.path, sessionID: "chat-bounded")
        let result = await center.awaitCompletion(id: id, timeoutSeconds: 0.3)
        // nil ДО завершения процесса (естественное завершение дало бы задачу):
        // под полной нагрузкой поллинг может проснуться поздно, но процесс
        // спит 600с — nil доказывает дедлайн-путь без wall-clock ассертов.
        #expect(result == nil)
        await center.cancel(id: id)
    }

    @Test("cancelling a sync run_command detaches it to background instead of killing (owner 2026-12-12)")
    func syncCancelDetachesToBackground() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-detach-\(UUID().uuidString)")
        let execTask = Task {
            await exec.execute(WebToolCall(
                name: "run_command", arguments: ["command": "sleep 600"]))
        }
        // Даём команде стартовать в центре.
        try await Task.sleep(nanoseconds: 300_000_000)
        execTask.cancel()
        let rendered = await execTask.value
        #expect(rendered.contains("detached to background"), "результат: \(rendered)")
        let id = extractBackgroundID(rendered)
        let taskID = try #require(id)
        // Процесс НЕ убит: задача всё ещё running в центре (Ctrl+Z-модель).
        let snapshot = await exec.services.backgroundCommands.task(id: taskID)
        #expect(snapshot?.state == .running)
        await exec.services.backgroundCommands.cancel(id: taskID)
    }

    @Test("cancelling the waiter resumes it promptly (F-TRT-1)")
    func waiterCancellationResumes() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BackgroundCommandCenter()
        let id = await center.start(
            command: "sleep 600", workingDirectory: root.path, sessionID: "chat-cancel-waiter")
        let waiter = Task { await center.awaitCompletion(id: id) }
        try await Task.sleep(nanoseconds: 200_000_000)
        waiter.cancel()
        let snapshot = await waiter.value
        // Отмена вернула ТЕКУЩИЙ (running) снимок, а не дождалась завершения:
        // естественное завершение sleep 600 невозможно за время теста.
        #expect(!snapshot.isCompleted)
        await center.cancel(id: id)
    }

    @Test("output buffer is capped with a truncation marker (F-TRT-4)")
    func outputBufferCapped() {
        let buffer = LockedOutputBuffer()
        buffer.append(Data(repeating: 0x61, count: 600_000))
        buffer.append(Data(repeating: 0x62, count: 600_000))
        let text = buffer.finish(out: Data(), err: Data())
        #expect(text.count < 1_100_000)
        #expect(text.contains("обрезан"))
    }

    @Test("finished tasks are pruned beyond fifty (F-TRT-4)")
    func finishedTasksPruned() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let center = BackgroundCommandCenter()
        var ids: [String] = []
        for _ in 0..<55 {
            let id = await center.start(
                command: "true", workingDirectory: root.path, sessionID: "chat-prune")
            _ = await center.awaitCompletion(id: id)
            ids.append(id)
        }
        #expect(await center.task(id: ids[0]) == nil)
        #expect(await center.task(id: ids[54]) != nil)
    }

    @Test("list_background показывает задачи своего чата")
    func listBackgroundShowsSessionTasks() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-bg-3")
        let started = await exec.execute(WebToolCall(
            name: "run_command",
            arguments: ["command": "tail -f /dev/null", "background": "true"]))
        #expect(started.contains("background task started"))
        let list = await exec.execute(WebToolCall(name: "list_background", arguments: [:]))
        #expect(list.contains("tail -f"), "список должен показать команду: \(list)")
        if let id = extractBackgroundID(started) {
            await exec.services.backgroundCommands.cancel(id: id)
        }
    }

    @Test("алиасы новых тулов канонизируются, схема требует id")
    func aliasesAndSchema() {
        #expect(WebToolProtocolEmulator.canonicalToolName("wait_background") == "wait_background")
        #expect(WebToolProtocolEmulator.canonicalToolName("await_background") == "wait_background")
        #expect(WebToolProtocolEmulator.canonicalToolName("list_background") == "list_background")
        #expect(WebToolProtocolEmulator.canonicalToolName("background_list") == "list_background")
        let missing = WebToolProtocolEmulator.validate(
            WebToolCall(name: "wait_background", arguments: [:]),
            projectRoot: "/tmp/proj", accessLevel: .fullAccess)
        #expect(missing != nil)
    }

    @Test("wait/list_background не требуют одобрения и разрешены в plan")
    func waitListPlanPolicy() {
        let wait = WebToolCall(name: "wait_background", arguments: ["id": "x"])
        let list = WebToolCall(name: "list_background", arguments: [:])
        #expect(PlanModeToolPolicy.decision(for: wait, mode: .plan) == .execute)
        #expect(PlanModeToolPolicy.decision(for: list, mode: .plan) == .execute)
        #expect(WebToolAccessGate.permission(for: wait, accessLevel: .askBeforeChanges) == .allow)
        #expect(WebToolAccessGate.permission(for: list, accessLevel: .askBeforeChanges) == .allow)
    }

    @Test("параллельный батч: только независимые вызовы")
    func parallelEligibility() {
        // Читающие — можно параллельно.
        #expect(ParallelToolBatchLogic.isEligible(WebToolCall(name: "read_file", arguments: ["path": "a"])))
        #expect(ParallelToolBatchLogic.isEligible(WebToolCall(name: "grep", arguments: ["pattern": "x"])))
        #expect(ParallelToolBatchLogic.isEligible(WebToolCall(name: "list_dir", arguments: ["path": "."])))
        #expect(ParallelToolBatchLogic.isEligible(WebToolCall(name: "wait_background", arguments: ["id": "x"])))
        // Фоновая shell-команда — параллельна (стартует и возвращает id).
        #expect(ParallelToolBatchLogic.isEligible(WebToolCall(
            name: "run_command", arguments: ["command": "sleep 1", "background": "true"])))
        // Синхронная shell-команда блокирует надолго — последовательно.
        #expect(!ParallelToolBatchLogic.isEligible(WebToolCall(
            name: "run_command", arguments: ["command": "sleep 1"])))
        // Мутации и интерактив — строго последовательно, порядок важен.
        #expect(!ParallelToolBatchLogic.isEligible(WebToolCall(
            name: "write_file", arguments: ["path": "a", "content": "b"])))
        #expect(!ParallelToolBatchLogic.isEligible(WebToolCall(
            name: "edit_file", arguments: ["path": "a", "old": "x", "new": "y"])))
        #expect(!ParallelToolBatchLogic.isEligible(WebToolCall(name: "ask_user", arguments: ["question": "q"])))
        #expect(!ParallelToolBatchLogic.isEligible(WebToolCall(name: "task", arguments: ["description": "d", "prompt": "p"])))
        #expect(!ParallelToolBatchLogic.isEligible(WebToolCall(name: "todo_write", arguments: ["todos": "[]"])))
    }

    @Test("несколько фоновых задач одного чата завершаются независимо")
    func multipleBackgroundTasksIndependent() async throws {
        // Повторы: гонка «cancel → wait до слияния вывода из пайпов»
        // плавала только под нагрузкой (outputSettled, 14.12).
        for iteration in 0..<5 {
            try await cancelWaitRound(iteration: iteration)
        }
    }

    private func cancelWaitRound(iteration: Int) async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let exec = makeExecutor(root: root, session: "chat-bg-multi-\(iteration)")
        let s1 = await exec.execute(WebToolCall(name: "run_command",
            arguments: ["command": "echo one; tail -f /dev/null", "background": "true"]))
        let s2 = await exec.execute(WebToolCall(name: "run_command",
            arguments: ["command": "echo two; tail -f /dev/null", "background": "true"]))
        guard let id1 = extractBackgroundID(s1), let id2 = extractBackgroundID(s2), id1 != id2 else {
            Issue.record("background старты должны дать разные id: \(s1) / \(s2)")
            return
        }
        // Shell должен успеть выполнить echo до отмены: без этого ожидания
        // SIGTERM убивает процесс до вывода, и «вывод потерян» — гонка теста,
        // а не центра (liveOutput обновляется накопителем раз в секунду).
        for id in [id1, id2] {
            var waited: TimeInterval = 0
            while waited < 10 {
                let snapshot = await exec.services.backgroundCommands.task(id: id)
                if (snapshot?.liveOutput ?? "").contains("one")
                    || (snapshot?.liveOutput ?? "").contains("two") { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
                waited += 0.1
            }
        }
        await exec.services.backgroundCommands.cancel(id: id1)
        await exec.services.backgroundCommands.cancel(id: id2)
        let w2 = await exec.execute(WebToolCall(name: "wait_background", arguments: ["id": id2]))
        let w1 = await exec.execute(WebToolCall(name: "wait_background", arguments: ["id": id1]))
        #expect(w1.contains("one"), "итерация \(iteration): \(w1)")
        #expect(w2.contains("two"), "итерация \(iteration): \(w2)")
    }
}
