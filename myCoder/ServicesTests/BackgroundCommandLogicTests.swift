import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
@testable import MyCoderServicesExecution
import MyCoderTestSupport

/// Фоновый терминал (директива 2026-11-09): команда, запущенная моделью,
/// выполняется в фоне, не блокируя отправку новых сообщений; статус виден в
/// правом сайдбаре; по завершении результат уходит модели.
@MainActor
@Suite("Фоновый терминал — логика")
struct BackgroundCommandLogicTests {

    @Test("Формат результата включает вывод и код возврата")
    func renderResultIncludesOutputAndExit() {
        let text = BackgroundCommandLogic.renderResult(output: "готово", exitCode: 0)
        #expect(text.contains("готово"))
        #expect(text.contains("exit 0"))
    }

    @Test("Активные задачи сортируются по времени запуска (новые сверху)")
    func activeTasksNewestFirst() {
        let old = BackgroundCommandTask(id: "1", command: "a", workingDirectory: "/", createdAt: Date(timeIntervalSince1970: 1000))
        let new = BackgroundCommandTask(id: "2", command: "b", workingDirectory: "/", createdAt: Date(timeIntervalSince1970: 2000))
        let sorted = BackgroundCommandLogic.sortedActive([old, new])
        #expect(sorted.map(\.id) == ["2", "1"])
    }

    @Test("Задача готовa, когда есть вывод и код возврата")
    func taskCompletedWhenOutputCaptured() {
        var task = BackgroundCommandTask(id: "1", command: "ls", workingDirectory: "/")
        #expect(!task.isCompleted)
        task.output = "file.txt"
        task.exitCode = 0
        #expect(task.isCompleted)
    }

    @Test("Терминал показывает только команды своего чата")
    func visibleTasksAreBoundToChat() {
        let mine = BackgroundCommandTask(
            id: "mine", command: "echo mine", workingDirectory: "/",
            sessionID: "chat-a"
        )
        let foreign = BackgroundCommandTask(
            id: "foreign", command: "echo foreign", workingDirectory: "/",
            sessionID: "chat-b"
        )
        let visible = BackgroundCommandLogic.visibleTasks(
            [mine, foreign], sessionID: "chat-a"
        )
        #expect(visible.map(\.id) == ["mine"])
    }

    @Test("Без выбранного чата терминал не показывает чужие команды")
    func visibleTasksEmptyWithoutChat() {
        let task = BackgroundCommandTask(
            id: "1", command: "echo", workingDirectory: "/", sessionID: "chat-a"
        )
        #expect(BackgroundCommandLogic.visibleTasks([task], sessionID: nil).isEmpty)
    }

    @Test("В терминале остаются только 10 последних команд чата")
    func visibleTasksKeepLastTen() {
        let tasks = (0..<14).map { index in
            BackgroundCommandTask(
                id: "\(index)",
                command: "echo \(index)",
                workingDirectory: "/",
                createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                sessionID: "chat-a"
            )
        }
        let visible = BackgroundCommandLogic.visibleTasks(tasks, sessionID: "chat-a")
        #expect(visible.count == BackgroundCommandLogic.maxVisibleTasks)
        #expect(visible.map(\.id) == (4..<14).reversed().map(String.init))
    }

    @Test("Активные команды идут раньше завершённых, внутри — новые сверху")
    func visibleTasksOrderActiveFirst() {
        var finished = BackgroundCommandTask(
            id: "finished", command: "echo done", workingDirectory: "/",
            createdAt: Date(timeIntervalSince1970: 3000),
            sessionID: "chat-a"
        )
        finished.exitCode = 0
        finished.finishedAt = Date(timeIntervalSince1970: 4000)
        let active = BackgroundCommandTask(
            id: "active", command: "sleep 1", workingDirectory: "/",
            createdAt: Date(timeIntervalSince1970: 1000),
            sessionID: "chat-a"
        )
        let visible = BackgroundCommandLogic.visibleTasks(
            [finished, active], sessionID: "chat-a"
        )
        #expect(visible.map(\.id) == ["active", "finished"])
    }

    @Test("Панель терминала показывает только активные команды своего чата")
    func activeTasksExcludeFinishedAndForeign() {
        var finished = BackgroundCommandTask(
            id: "finished", command: "echo done", workingDirectory: "/",
            createdAt: Date(timeIntervalSince1970: 3000),
            sessionID: "chat-a"
        )
        finished.exitCode = 0
        let activeOld = BackgroundCommandTask(
            id: "old", command: "sleep 10", workingDirectory: "/",
            createdAt: Date(timeIntervalSince1970: 1000), sessionID: "chat-a"
        )
        let activeNew = BackgroundCommandTask(
            id: "new", command: "sleep 20", workingDirectory: "/",
            createdAt: Date(timeIntervalSince1970: 2000), sessionID: "chat-a"
        )
        let foreign = BackgroundCommandTask(
            id: "foreign", command: "sleep 30", workingDirectory: "/",
            createdAt: Date(timeIntervalSince1970: 4000), sessionID: "chat-b"
        )
        let active = BackgroundCommandLogic.activeTasks(
            [finished, activeOld, activeNew, foreign], sessionID: "chat-a")
        // Завершённая и чужая строки в панель не попадают (owner 2026-12-13).
        #expect(active.map(\.id) == ["new", "old"])
        #expect(BackgroundCommandLogic.activeTasks([activeOld], sessionID: nil).isEmpty)
    }

    @Test("Активные команды панели ограничены лимитом")
    func activeTasksCapped() {
        let tasks = (0..<14).map { index in
            BackgroundCommandTask(
                id: "\(index)", command: "sleep \(index)", workingDirectory: "/",
                createdAt: Date(timeIntervalSince1970: TimeInterval(index)),
                sessionID: "chat-a")
        }
        let active = BackgroundCommandLogic.activeTasks(tasks, sessionID: "chat-a")
        #expect(active.count == BackgroundCommandLogic.maxVisibleTasks)
        #expect(active.map(\.id) == (4..<14).reversed().map(String.init))
    }

    @Test("Правая панель читает активный срез, инъекция чата — полный (owner 2026-12-13)")
    func terminalReadsActiveSuffixOnly() throws {
        let terminal = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Components/TerminalSection.swift")
        #expect(terminal.contains("activeSnapshot(sessionID:"))
        #expect(!terminal.contains("snapshot(sessionID: sessionID)"))
        // Инъекция фонового результата в чат обязана видеть завершённые
        // задачи: её вызов snapshot(sessionID:) не переключаем.
        let chat = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/ChatPanelView+DirectOpenAI.swift")
        #expect(chat.contains("snapshot(sessionID:"))
    }

    @Test("Живая команда видна в активном срезе панели, завершённая — нет")
    func activeSnapshotDropsCompletedLiveTask() async {
        let center = BackgroundCommandCenter.shared
        let sessionID = "panel-live-\(UUID().uuidString)"
        let id = await center.start(
            command: "sleep 30", workingDirectory: "/tmp", sessionID: sessionID)
        let active = await center.activeSnapshot(sessionID: sessionID)
        let all = await center.snapshot()
        let mine = all.filter { $0.id == id }
        // Под параллельной нагрузкой процесс может не успеть стартовать за
        // окно проверки: сообщение показывает состояние, а не только «false».
        #expect(active.contains { $0.id == id },
                "active=\(active.map(\.id)) mine=\(mine.map { ($0.id, $0.state.rawValue) })")

        // Завершаем отменой: естественное ожидание sleep 30 под нагрузкой
        // не укладывалось в окно проверки активной записи.
        await center.cancel(id: id)
        var finished = false
        for _ in 0..<200 {
            if await center.snapshot().first(where: { $0.id == id })?.isCompleted == true {
                finished = true
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(finished, "команда не завершилась за 20 с")

        // Панель: завершённой строки больше нет.
        let after = await center.activeSnapshot(sessionID: sessionID)
        #expect(!after.contains { $0.id == id })
        // Полный снимок для инъекции в чат: завершённая строка остаётся.
        let full = await center.snapshot(sessionID: sessionID)
        #expect(full.contains { $0.id == id })
    }

    @Test("Заголовок задачи для сайдбара содержит команду")
    func titleContainsCommand() {
        let task = BackgroundCommandTask(id: "1", command: "find / -name '*.log'", workingDirectory: "/")
        #expect(task.displayTitle.contains("find"))
    }

    @Test("Буфер объединяет накопленный вывод и остатки пайпов")
    func lockedOutputBufferFinishesAllOutput() {
        let buffer = LockedOutputBuffer()
        buffer.append(Data("stdout\n".utf8))
        buffer.append(Data("stderr\n".utf8))

        let text = buffer.finish(
            out: Data("last-out\n".utf8),
            err: Data("last-err".utf8)
        )

        #expect(text == "stdout\nstderr\nlast-out\nlast-err")
    }

    @Test("Буфер не теряет данные при параллельной записи")
    func lockedOutputBufferAcceptsConcurrentAppends() {
        let buffer = LockedOutputBuffer()
        let chunk = Data("x".utf8)

        DispatchQueue.concurrentPerform(iterations: 1_000) { _ in
            buffer.append(chunk)
        }

        #expect(buffer.finish(out: Data(), err: Data()).count == 1_000)
    }

    @Test("Фоновая команда выполняется и возвращает вывод")
    func backgroundRunReturnsOutput() async {
        let id = await BackgroundCommandCenter.shared.start(
            command: "echo hello-bg",
            workingDirectory: "/tmp"
        )
        let task = await BackgroundCommandCenter.shared.awaitCompletion(id: id)
        #expect(task.isCompleted)
        #expect(task.exitCode == 0)
        #expect(task.output.contains("hello-bg"))
    }

    @Test("Команда с ошибкой возвращает ненулевой код")
    func backgroundRunCapturesExitCode() async {
        let id = await BackgroundCommandCenter.shared.start(
            command: "exit 7",
            workingDirectory: "/tmp"
        )
        let task = await BackgroundCommandCenter.shared.awaitCompletion(id: id)
        #expect(task.isCompleted)
        #expect(task.exitCode == 7)
        #expect(task.output.contains("exit 7"))
    }

    @Test("Фоновая задача помнит чат, который её запустил")
    func backgroundRunKeepsSessionID() async {
        let sessionID = "chat-\(UUID().uuidString)"
        let id = await BackgroundCommandCenter.shared.start(
            command: "echo bound-to-chat",
            workingDirectory: "/tmp",
            sessionID: sessionID
        )
        let task = await BackgroundCommandCenter.shared.awaitCompletion(id: id)
        #expect(task.sessionID == sessionID)
        let mine = await BackgroundCommandCenter.shared.snapshot(sessionID: sessionID)
        #expect(mine.contains { $0.id == id })
        let foreign = await BackgroundCommandCenter.shared.snapshot(
            sessionID: "chat-other-\(UUID().uuidString)"
        )
        #expect(!foreign.contains { $0.id == id })
    }

    @Test("Завершённую задачу можно убрать, активную — нельзя")
    func removeOnlyCompletedTasks() async {
        let sessionID = "chat-\(UUID().uuidString)"
        let id = await BackgroundCommandCenter.shared.start(
            command: "echo removable",
            workingDirectory: "/tmp",
            sessionID: sessionID
        )
        _ = await BackgroundCommandCenter.shared.awaitCompletion(id: id)
        let removed = await BackgroundCommandCenter.shared.remove(id: id)
        #expect(removed)
        let snapshot = await BackgroundCommandCenter.shared.snapshot(sessionID: sessionID)
        #expect(!snapshot.contains { $0.id == id })

        // Долго живущий процесс: под нагрузкой полного прогона 30с могло не
        // хватить до проверки remove (процесс успевал завершиться сам).
        // 3600с, а не 120с: под полной нагрузкой тело теста может идти
        // сотни секунд, и короткий sleep успевает завершиться сам (прогон
        // 2026-12-09: 545с — задача стала completed до проверки отмены).
        let runningID = await BackgroundCommandCenter.shared.start(
            command: "sleep 3600",
            workingDirectory: "/tmp",
            sessionID: sessionID
        )
        // Под нагрузкой полного прогона процесс может не успеть появиться в
        // снапшоте, тогда remove увидит «завершённую» запись. Ждём появления.
        for _ in 0..<1200 {
            let snapshot = await BackgroundCommandCenter.shared.snapshot(sessionID: sessionID)
            if snapshot.contains(where: { $0.id == runningID }) { break }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        let runningRemoved = await BackgroundCommandCenter.shared.remove(id: runningID)
        #expect(!runningRemoved)
        // cancel terminates the process; there is no guarantee the completion
        // continuation fires for a forcibly terminated command, so do not
        // await it here (that would hang the whole suite under load).
        await BackgroundCommandCenter.shared.cancel(id: runningID)
    }

    @Test("Отмена закрывает задачу, а не только процесс")
    func cancelClosesTask() async {
        let center = BackgroundCommandCenter.shared
        // Под нагрузкой полного прогона процесс может не стартовать вовсе
        // (fork-отказ) — тогда задача честно completed, и отменять нечего.
        // Добиваемся именно running-задачи (предмет теста), до 5 попыток.
        var id = ""
        for _ in 0..<5 {
            // Долгий sleep: под нагрузкой тело теста идёт сотни секунд, и
            // 60с процессов успевал завершиться до проверки running-состояния
            // (прогон 2026-12-09). Предмет теста — отмена активной задачи.
            let candidate = await center.start(command: "sleep 3600", workingDirectory: "/tmp", sessionID: "chat-1")
            let active = await center.activeTasks()
            if active.contains(where: { $0.id == candidate }) {
                id = candidate
                break
            }
            await center.cancel(id: candidate)
        }
        #expect(!id.isEmpty, "не удалось запустить running-задачу за 5 попыток")
        guard !id.isEmpty else { return }
        let activeBefore = await center.activeTasks()
        #expect(activeBefore.contains { $0.id == id })
        await center.cancel(id: id)
        // Задача закрыта: ждущий агент получит результат, а не повиснет.
        let activeAfter = await center.activeTasks()
        #expect(!activeAfter.contains { $0.id == id })
        let all = await center.snapshot()
        #expect(all.first(where: { $0.id == id })?.state == .terminated)
        // Отмена идемпотентна.
        await center.cancel(id: id)
        let allAgain = await center.snapshot()
        #expect(allAgain.first(where: { $0.id == id })?.state == .terminated)
    }

    @Test("Фон — только серверам и вотчерам; сборки и тесты синхронно (F4, owner 2026-12-12)")
    func backgroundGateAllowsOnlyLongRunning() {
        for cmd in ["npm run dev", "pnpm dev", "vite", "npx serve dist", "python3 -m http.server 8000",
                    "tail -f app.log", "watch ls", "npm run dev -- --port 5173", "nodemon server.js",
                    "php artisan serve", "tsc --watch"] {
            #expect(BackgroundCommandLogic.isBackgroundWorthy(command: cmd), "фон разрешён: \(cmd)")
        }
        for cmd in ["xcodebuild build", "swift build -c release", "cargo build", "cargo test",
                    "npm run build", "make all", "swift test", "vite build", "npx vitest run"] {
            #expect(!BackgroundCommandLogic.isBackgroundWorthy(command: cmd), "сборка/тест синхронно: \(cmd)")
        }
        for cmd in ["echo bg-hello", "wc -c *.js", "ls -la", "grep -rn foo .", "cat file.txt", "sleep 5", "pwd", ""] {
            #expect(!BackgroundCommandLogic.isBackgroundWorthy(command: cmd), "фон запрещён короткой команде: \(cmd)")
        }
    }

    @Test("Завершение фона — часть вызова инструмента для спойлера, не текст")
    func backgroundCompletionPartIsToolCall() {
        var task = BackgroundCommandTask(id: "task-1", command: "tail -f app.log", workingDirectory: "/tmp")
        task.output = "started"
        task.exitCode = 0
        let part = BackgroundCommandLogic.completionPart(for: task)
        guard case .toolCall(let name, let args, let result, let callID) = part else {
            Issue.record("ожидался .toolCall")
            return
        }
        #expect(name == BackgroundCommandLogic.completionToolName)
        #expect(BackgroundCommandLogic.isCompletionToolName(name))
        #expect(args.contains("tail -f app.log"))
        #expect(result?.contains("started") == true)
        #expect(result?.contains("exit 0") == true)
        #expect(callID == "task-1")
    }

    @Test("Заголовок завершения фона говорит о результате, а не о запуске")
    func completionTitle() {
        let title = ToolCallPresentationLogic.title(
            name: BackgroundCommandLogic.completionToolName,
            args: #"{"background":"true","command":"npm run dev"}"#
        )
        #expect(title == "Background · npm run dev")
    }

    // T10 (ревью 2026-12-13): вывод до 1 МБ уходил модели целиком.
    @Test("long command output keeps head and tail within the cap")
    func longOutputIsBounded() {
        let output = "HEAD" + String(repeating: "x", count: 200_000) + "TAIL"
        let text = BackgroundCommandLogic.renderResult(output: output, exitCode: 1)
        #expect(text.count < BackgroundCommandLogic.maxResultChars + 300)
        #expect(text.hasPrefix("HEAD"))
        #expect(text.contains("TAIL\n(exit 1)"))
        #expect(text.contains("output truncated"))
        #expect(BackgroundCommandLogic.renderResult(output: "ok", exitCode: 0) == "ok\n(exit 0)")
    }

    @Test("shell-фон: конечный одиночный & в строке команды")
    func shellBackgroundDetection() {
        #expect(BackgroundCommandLogic.isShellBackgrounded(command: "python3 -m http.server 8765 &"))
        #expect(BackgroundCommandLogic.isShellBackgrounded(command: "python3 -m http.server 8765 &\nsleep 1\necho up"))
        #expect(!BackgroundCommandLogic.isShellBackgrounded(command: "echo a && echo b"))
        #expect(!BackgroundCommandLogic.isShellBackgrounded(command: "swift build"))
        #expect(!BackgroundCommandLogic.isShellBackgrounded(command: ""))
    }

    @Test("Секция терминалов: работающие с командами и временем, завершённые не попадают")
    func runningTerminalsSectionFormat() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let running = BackgroundCommandTask(
            id: "abcdef123456", command: "python3 -m http.server 8765 &\nsleep 1",
            workingDirectory: "/tmp", createdAt: now.addingTimeInterval(-90), sessionID: "s")
        var done = running
        done.exitCode = 0
        let section = BackgroundCommandLogic.runningTerminalsSection(
            tasks: [done, running], now: now)
        #expect(section?.contains("работает 1 мин") == true)
        #expect(section?.contains("python3 -m http.server 8765 & sleep 1") == true)
        #expect(section?.contains("id=abcdef12") == true)
        #expect(BackgroundCommandLogic.runningTerminalsSection(tasks: [done], now: now) == nil)
        #expect(BackgroundCommandLogic.runningTerminalsSection(tasks: [], now: now) == nil)
    }

    @Test("Инъекция completion ждёт settled-вывода")
    func completionReportRequiresSettledOutput() {
        var task = BackgroundCommandTask(
            id: "t1", command: "echo hi", workingDirectory: "/tmp", sessionID: "s")
        task.exitCode = 0
        #expect(!BackgroundCommandLogic.needsCompletionReport(task, reported: []))
        task.outputSettled = true
        #expect(BackgroundCommandLogic.needsCompletionReport(task, reported: []))
        #expect(!BackgroundCommandLogic.needsCompletionReport(task, reported: ["t1"]))
    }
}
