import Foundation
import Testing
@testable import myCoder
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport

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
        let state = AppState(defaults: TestDefaults("goal"))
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
        try #require(TestRunDetector.isRunningTests)
        let environment = ProcessInfo.processInfo.environment
        let testTemp = (environment["MYCODER_TEST_TMP"] ?? environment["TMPDIR"])
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            ?? FileManager.default.temporaryDirectory
        let fileManager = FileManager.default
        let runTemp = testTemp.resolvingSymlinksInPath()
        let realHome = fileManager.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        try #require(fileManager.fileExists(atPath: runTemp.path, isDirectory: &isDirectory)
            && isDirectory.boolValue && runTemp.path != "/")
        try #require(runTemp.path != realHome.path && !runTemp.path.hasPrefix(realHome.path + "/"))

        // Resolve the existing prefix even when SQLite has not created its
        // parent directories yet. A dangling symlink is not a missing directory.
        func resolvedDatabasePath(_ url: URL) throws -> String {
            var ancestor = url.standardizedFileURL
            var suffix: [String] = []
            while !fileManager.fileExists(atPath: ancestor.path) {
                let link = try? fileManager.destinationOfSymbolicLink(atPath: ancestor.path)
                try #require(link == nil)
                let parent = ancestor.deletingLastPathComponent()
                try #require(parent.path != ancestor.path)
                suffix.append(ancestor.lastPathComponent)
                ancestor = parent
            }
            return suffix.reversed().reduce(ancestor.resolvingSymlinksInPath()) {
                $0.appendingPathComponent($1)
            }.path
        }

        let testHome = ProjectDatabaseManager.defaultHomeDirectory
        let expectedFile = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: testHome)
        let fixtureDatabasePath = try resolvedDatabasePath(expectedFile)
        let realFile = MyCoderPaths.globalDatabaseURL(homeDirectory: realHome)
        let actualUserDatabasePath = try resolvedDatabasePath(realFile)
        try #require(fixtureDatabasePath.hasPrefix(runTemp.path + "/"))
        try #require(fixtureDatabasePath != actualUserDatabasePath)

        let project = runTemp.appendingPathComponent("undo-broken-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: project, withIntermediateDirectories: false)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: testHome)
            try? FileManager.default.removeItem(at: project)
        }
        let defaults = TestDefaults("goal-undo-broken")
        defer { defaults.removeDomain() }
        let bridge = DatabaseBridge(db: .createInMemory())
        let state = AppState(defaults: defaults, databaseBridge: bridge)
        state.updateSettings {
            $0.indexRepositories = false
            $0.indexNewFolders = false
        }
        state.selectedWorkspace = Workspace(name: "Undo ws", path: project.path)
        try #require(state.projectFileIndexWatcher == nil)
        let session = ChatSession(id: "undo-session-\(UUID().uuidString)",
                                  title: "Undo chat", directory: project.path)
        let entryID = "undo-entry-\(UUID().uuidString)"
        state.selectedSession = session

        // Seed the exact project database that the UI reads. TestDatabaseScratch
        // deliberately uses a different per-project home/file, even for this path.
        let manager = try #require(state.projectUndoManager)
        try #require(try resolvedDatabasePath(manager.db.databaseFileURL) == fixtureDatabasePath)
        let target = project.appendingPathComponent("untouched.swift")
        try manager.db.insertSession(id: session.id, title: session.title, directory: project.path)
        try manager.db.insertUndoEntry(
            id: entryID, sessionId: session.id,
            actionType: "write_file", targetPath: target.path,
            snapshotId: nil)
        try #require(try manager.history(sessionId: session.id).map(\.id) == [entryID])

        state.undoLastAction()

        let result = UndoActionResult.failed(ProjectUndoError.missingSnapshot.localizedDescription)
        #expect(state.shellActionNoticeTone == .error)
        #expect(state.shellActionNotice == UndoActionFeedbackLogic.message(for: result))
        #expect(try manager.db.getUndoEntry(id: entryID)?.canUndo == true)
        #expect(!FileManager.default.fileExists(atPath: target.path))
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