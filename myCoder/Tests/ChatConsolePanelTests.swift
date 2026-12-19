import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Консоль чата (owner 2026-12-15): отдельная панель у ПРАВОГО края окна,
/// правая панель Git/План/Цель не меняется; консоль и левый сайдбар
/// «Проекты» взаимоисключающие — открыл одно, другое закрылось. Стиль —
/// «хакерский» терминал. Плюс временный статус ошибки/повтора рядом с
/// «Генерация...».
@MainActor
@Suite("Консоль чата: отдельная правая панель")
struct ChatConsolePanelTests {

    private func makeState() throws -> AppState {
        let defaults = TestDefaults("console")
        return AppState(defaults: defaults)
    }

    @Test("по умолчанию консоль закрыта, проекты открыты")
    func defaults() throws {
        let state = try makeState()
        #expect(state.consoleVisible == false)
        #expect(state.sidebarVisible == true)
    }

    @Test("открыл консоль — левый сайдбар остался, проекты закрылись")
    func openingConsoleHidesProjects() throws {
        let state = try makeState()
        state.showGoal = true
        state.consoleVisible = true
        #expect(state.sidebarVisible, "консоль больше не прячет левый сайдбар (владелец 17.12)")
        #expect(!state.showGoal)
    }

    @Test("открыл проекты — консоль осталась: панели независимы")
    func openingProjectsKeepsConsole() throws {
        let state = try makeState()
        state.consoleVisible = true
        state.sidebarVisible = true
        #expect(state.consoleVisible)
    }

    @Test("закрытие одной панели другую не открывает")
    func closingDoesNotReopenOther() throws {
        let state = try makeState()
        state.consoleVisible = true
        state.consoleVisible = false
        #expect(state.sidebarVisible)
        state.sidebarVisible = false
        #expect(state.consoleVisible == false)
    }

    @Test("повторное включение того же значения ничего не ломает")
    func repeatedToggleIsIdempotent() throws {
        let state = try makeState()
        state.consoleVisible = true
        state.consoleVisible = true
        #expect(state.consoleVisible && state.sidebarVisible)
    }

    @Test("консоль рисуется справа или снизу по выбору пользователя")
    func layoutWiring() throws {
        let content = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ContentView.swift")
        #expect(content.contains("appState.consolePlacement == .rightSidebar"))
        #expect(content.contains("appState.consolePlacement == .bottomPanel"))
        // Правая панель «Проекты» не содержит консоль: её рисует ContentView
        // отдельным оверлеем (проверено выше по placement).
    }

    @Test("кнопки консоли переключают consoleVisible, а не правую панель")
    func buttonsToggleConsole() throws {
        let top = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/TopBarView.swift")
        #expect(top.contains("appState.consoleVisible.toggle()"))
        let body = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Body.swift")
        #expect(body.contains("appState.consoleVisible = true"))
        #expect(body.contains("GenerationStatusText("))
    }

    @Test("Две консоли и индикаторы читают только журнал своего окружения")
    func independentViewsReadTheirLiveConsole() async {
        let a = AppEnvironment()
        let b = AppEnvironment()
        let session = "same-chat"
        let panelA = ChatConsolePanel(console: a.console, sessionID: session)
        let panelB = ChatConsolePanel(console: b.console, sessionID: session)
        let statusA = GenerationStatusText(sessionID: session, retrySignal: RetryNowSignal(), store: a.console.store)
        let statusB = GenerationStatusText(sessionID: session, retrySignal: RetryNowSignal(), store: b.console.store)
        #expect(panelA.allEntries.isEmpty && panelB.allEntries.isEmpty)
        #expect(statusA.currentStatus == nil && statusB.currentStatus == nil)

        await a.console.record(session, "A line")
        a.console.store.setStatus(sessionID: session, "A retry")
        #expect(panelA.allEntries.map(\.text) == ["A line"])
        #expect(statusA.currentStatus == "A retry")
        #expect(panelB.allEntries.isEmpty)
        #expect(statusB.currentStatus == nil)

        await b.console.record(session, "B line")
        b.console.store.setStatus(sessionID: session, "B retry")
        a.console.store.setStatus(sessionID: session, nil)
        #expect(panelA.allEntries.map(\.text) == ["A line"])
        #expect(statusA.currentStatus == nil)
        #expect(panelB.allEntries.map(\.text) == ["B line"])
        #expect(statusB.currentStatus == "B retry")
    }

    @Test("статус повтора: ставится, тот же текст не дублируется, снимается nil")
    func statusLifecycle() {
        let store = GenerationLogStore()
        store.setStatus(sessionID: "s", "⚠︎ HTTP 429 — повтор 2 из 10")
        #expect(store.status(sessionID: "s") == "⚠︎ HTTP 429 — повтор 2 из 10")
        #expect(store.status(sessionID: "other") == nil)
        store.setStatus(sessionID: "", "x")
        #expect(store.statusBySession[""] == nil)
        store.setStatus(sessionID: "s", nil)
        #expect(store.status(sessionID: "s") == nil)
    }

    @Test("строка повтора: ошибка провайдера, номер попытки и пауза")
    func retryNoticeText() {
        let notice = RetryNotice(
            nextAttempt: 2, maxAttempts: 10, delaySeconds: 1,
            error: DirectChatError.http(status: 429, body: #"{"error":{"message":"Free tier limit reached"}}"#))
        #expect(notice.text.contains("HTTP 429: Free tier limit reached"))
        #expect(notice.text.contains("2"))
        #expect(notice.text.contains("10"))
        #expect(!notice.text.contains("{"), "тело JSON не попадает в статус")
    }

    @Test("onRetry вызывается перед каждым повтором с номером попытки")
    func onRetryIsCalled() async throws {
        actor Box { var attempts: [Int] = []; func add(_ n: Int) { attempts.append(n) } }
        let box = Box()
        var calls = 0
        let value = try await RequestRetryPolicy.withRetries(attempts: 3, sleep: { _ in }, jitter: { 0 }, onRetry: { notice in
            await box.add(notice.nextAttempt)
        }) { () async throws -> Int in
            calls += 1
            if calls < 3 { throw DirectChatError.emptyResponse }
            return 42
        }
        #expect(value == 42)
        #expect(await box.attempts == [2, 3])
    }

    @Test("консоль: строка без переводов строк и обрезана до лимита")
    func consoleLineSanitized() {
        let line = ChatConsoleLog.sanitize("a\nb\r\nc\td")
        #expect(line == "a ⏎ b ⏎ c d")
        let long = ChatConsoleLog.sanitize(String(repeating: "x", count: 1000))
        #expect(long.hasPrefix(String(repeating: "x", count: ChatConsoleLog.maxLineLength)))
        #expect(long.hasSuffix("…(+600)"))
    }

    @Test("консоль пишет строки в файл чата")
    func consoleFileSink() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("console-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = ChatConsoleFileSink(directory: dir)
        await sink.append(sessionID: "ABC-1", line: "→ request #1", date: Date())
        await sink.append(sessionID: "ABC-1", line: "← reply #1", date: Date())
        await sink.append(sessionID: "../evil", line: "x", date: Date())
        await sink.flush()
        let text = try String(contentsOf: dir.appendingPathComponent("ABC-1.log"), encoding: .utf8)
        #expect(text.contains("→ request #1\n"))
        #expect(text.contains("← reply #1\n"))
        // Путь из id не выходит за папку логов.
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("evil.log").path))
    }

    @Test("файловая консоль использует общее ограничение LogFile")
    func consoleFileSinkRotates() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("console-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sink = ChatConsoleFileSink(directory: dir, maxBytes: 24, archiveCount: 4)
        await sink.append(sessionID: "ABC-1", line: "old", date: Date())
        await sink.append(sessionID: "ABC-1", line: "new", date: Date())
        await sink.flush()

        let url = dir.appendingPathComponent("ABC-1.log")
        #expect(try String(contentsOf: url, encoding: .utf8).contains("new"))
        #expect(try String(contentsOf: url.appendingPathExtension("1"), encoding: .utf8).contains("old"))
    }

    @Test("цвет строки по маркеру: запрос, ответ, предупреждение, ошибка, вызов")
    func lineKinds() {
        #expect(ChatConsoleLineKind.of("→ request #1") == .request)
        #expect(ChatConsoleLineKind.of("← reply #1 finish=length") == .reply)
        #expect(ChatConsoleLineKind.of("⚠︎ Ошибка запроса: HTTP 429") == .warning)
        #expect(ChatConsoleLineKind.of("✂︎ Провайдер оборвал ответ") == .warning)
        #expect(ChatConsoleLineKind.of("⏸ approval requested: write_file") == .warning)
        #expect(ChatConsoleLineKind.of("turn failed: Error 500") == .error)
        #expect(ChatConsoleLineKind.of("⚙︎ call write_file path=a.html") == .tool)
        #expect(ChatConsoleLineKind.of("✓ write_file → 20 B") == .tool)
        #expect(ChatConsoleLineKind.of("ctx stage: Подбираю скиллы") == .normal)
        #expect(ChatConsoleLineKind.of("") == .normal)
    }
}
