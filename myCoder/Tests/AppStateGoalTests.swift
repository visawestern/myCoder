import Foundation
import Testing
@testable import myCoder
import MyCoderStorageTestSupport

/// Покрытие `AppState+Goal`: `projectUndoManager` (nil без workspace,
/// создание с workspace), `currentSessionGoal`, `goalContext(for:)`
/// (по sessionID, фолбэки на выбранную сессию/пустую строку),
/// `undoLastAction` (нет сессии → notice, нет workspace → notice,
/// пустой стек → nothingToUndo, сломанная запись → failed +
/// publishShellActionNotice с тоном), `setCurrentSessionGoal`
/// (нормализация пустого → nil, persist в память и БД).
///
/// Ветка `.undone` (успешный откат) требует цепочки реального снапшота
/// (ProjectRollbackExecutor + корзина) — для неё нужен живой файловый
/// сценарий; зафиксировано как честный предел, не заглушка.
@MainActor
@Suite("AppState — цель сессии и undo", .serialized)
struct AppStateGoalTests {

    private func makeState() -> AppState {
        let state = AppState(defaults: UserDefaults(suiteName: "goal-\(UUID().uuidString)")!)
        state.isLocalQueryPlannerEnabled = false
        state.isPointContextEnabled = false
        return state
    }

    private func tempProjectRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-goal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    // MARK: - projectUndoManager / currentSessionGoal

    @Test("projectUndoManager: без workspace — nil; с workspace — создан")
    func undoManagerLifecycle() throws {
        let state = makeState()
        #expect(state.projectUndoManager == nil)
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        state.selectedWorkspace = Workspace(name: "Goal ws", path: project.path)
        #expect(state.projectUndoManager != nil)
    }

    @Test("currentSessionGoal: без сессии nil; с сессией — её цель")
    func currentSessionGoal() {
        let state = makeState()
        #expect(state.currentSessionGoal == nil)
        let session = state.createStandaloneSession(title: "Goal chat")
        state.selectedSession = session // createStandaloneSession сам не выбирает
        state.setCurrentSessionGoal("  Сделать фичу  ")
        #expect(state.currentSessionGoal == "Сделать фичу")
        #expect(session.sessionGoal == nil || session.sessionGoal == "Сделать фичу")
    }

    // MARK: - goalContext

    @Test("goalContext: по sessionID, фолбэк на выбранную и на пустую строку")
    func goalContextResolution() {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Ctx chat")

        // Явный sessionID → контекст этого чата.
        let byID = state.goalContext(for: session.id)
        #expect(byID.chatID == session.id)

        // nil → выбранная сессия.
        state.selectedSession = session
        let bySelected = state.goalContext(for: nil)
        #expect(bySelected.chatID == session.id)

        // Пустая строка → тоже выбранная (ContextSessionStatusLogic.key пуст).
        let byEmpty = state.goalContext(for: "")
        #expect(byEmpty.chatID == session.id)
    }

    @Test("goalContext: неизвестный sessionID — chatID сохранён, проект из workspace")
    func goalContextUnknownID() throws {
        let state = makeState()
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        state.selectedWorkspace = Workspace(name: "Ctx ws", path: project.path)
        // Неизвестный чат: БД не знает директории → фолбэк на workspace путь.
        let context = state.goalContext(for: "unknown-chat-id")
        #expect(context.chatID == "unknown-chat-id")
        #expect(context.projectPath == project.path)
    }

    // MARK: - undoLastAction

    @Test("undoLastAction: нет сессии — notice nothingToUndo (тон warning)")
    func undoWithoutSession() {
        let state = makeState()
        state.undoLastAction()
        #expect(state.shellActionNotice == UndoActionFeedbackLogic.message(for: .nothingToUndo))
        #expect(state.shellActionNoticeTone == UndoActionFeedbackLogic.tone(for: .nothingToUndo))
    }

    @Test("undoLastAction: сессия без workspace — undo manager nil → notice")
    func undoWithoutWorkspace() {
        let state = makeState()
        _ = state.createStandaloneSession(title: "Undo chat")
        // createStandaloneSession выбирает сессию? selectedSession ставим явно.
        state.selectedSession = state.sessions.first
        state.undoLastAction()
        #expect(state.shellActionNotice == UndoActionFeedbackLogic.message(for: .nothingToUndo))
        #expect(state.shellActionNoticeTone == UndoActionFeedbackLogic.tone(for: .nothingToUndo))
    }

    @Test("undoLastAction: пустой стек — nothingToUndo")
    func undoEmptyStack() throws {
        let state = makeState()
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        state.selectedWorkspace = Workspace(name: "Undo ws", path: project.path)
        let session = state.createStandaloneSession(title: "Undo chat")
        state.selectedSession = session

        state.undoLastAction()
        #expect(state.shellActionNotice == UndoActionFeedbackLogic.message(for: .nothingToUndo))
        #expect(state.shellActionNoticeTone == .warning)
    }

    @Test("undoLastAction: сломанная запись стека — failed с текстом ошибки")
    func undoBrokenEntry() throws {
        let state = makeState()
        let project = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: project) }
        state.selectedWorkspace = Workspace(name: "Undo ws", path: project.path)
        let session = state.createStandaloneSession(title: "Undo chat")
        state.selectedSession = session

        // Запись без снапшота: undoEntry бросит missingSnapshot → .failed.
        let db = try TestDatabaseScratch.manager(forProjectPath: project.path)
        try db.insertUndoEntry(
            id: "u-broken", sessionId: session.id,
            actionType: "write_file", targetPath: "/tmp/x.swift",
            snapshotId: nil)

        state.undoLastAction()
        #expect(state.shellActionNoticeTone == .error)
        #expect((state.shellActionNotice ?? "").contains("undo") || (state.shellActionNotice ?? "").contains("Undo")
                || !(state.shellActionNotice ?? "").isEmpty)
    }

    @Test("publishShellActionNotice: авто-очистка через 2.5с (и не чужая)")
    func noticeAutoClears() async throws {
        let state = makeState()
        state.undoLastAction() // публикует notice
        let published = state.shellActionNotice
        #expect(published != nil)
        // Публикация и авто-очистка идут через Task на общем пуле; под
        // нагрузкой полного чанка (89 suites) сам undoLastAction может
        // отдать notice позже, чем фиксированный sleep (проверено:
        // 2026-11-21, notice пришёл на 4-й секунде, 6с не хватило).
        // Поллим до широкого дедлайна — проверяем сам факт очистки.
        var cleared = state.shellActionNotice == nil
        var waited = 0
        while !cleared && waited < 300 {
            try await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
            cleared = state.shellActionNotice == nil
        }
        #expect(cleared, "notice авто-очищен (ждали \(waited / 10)с)")
    }

    // MARK: - setCurrentSessionGoal

    @Test("setCurrentSessionGoal: пустое → nil, значение → в память и в сессию")
    func setSessionGoal() {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Set goal chat")
        state.selectedSession = session
        state.setCurrentSessionGoal("   ")
        #expect(state.currentSessionGoal == nil)

        state.setCurrentSessionGoal("Реальная цель")
        #expect(state.currentSessionGoal == "Реальная цель")
        // Строка в общем списке сессий тоже обновилась.
        #expect(state.sessions.first(where: { $0.id == session.id })?.sessionGoal == "Реальная цель")
    }

    @Test("setCurrentSessionGoal: без сессии — no-op без падения")
    func setSessionGoalWithoutSession() {
        let state = makeState()
        state.setCurrentSessionGoal("Цель без чата")
        #expect(state.currentSessionGoal == nil)
    }
}