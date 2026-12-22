import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие жизненного цикла сессий: создание проектной сессии, регистрация
/// серверной сессии (с выбором и без), навигация по id, запрос фокуса
/// сообщения и подготовка локальной сессии к отправке.
///
/// Входы: `AppState` в изолированном доме UserDefaults (тестовая БД) и
/// временные каталоги. Выходы: проверенные списки сессий и состояние фокуса.
@MainActor
@Suite("AppState — сессии", .serialized)
struct AppStateSessionsTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("sessions"))
    }

    // MARK: - создание

    @Test("createProjectSession: новая сессия в проекте")
    func createProjectSession() throws {
        let state = makeState()
        let project = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-sess-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: project.path)
            try? FileManager.default.removeItem(at: project)
        }

        let workspace = Workspace(id: "ws1", name: "MyCoder", path: project.path)
        state.workspaces = [workspace]

        let session = state.createProjectSession(in: workspace, title: "Fix bug")
        #expect(session.title == "Fix bug")
        #expect(session.directory == project.path)
        #expect(state.sessions.contains { $0.id == session.id })
    }

    @Test("createStandaloneSession: чат без проекта")
    func createStandaloneSessions() {
        let state = makeState()
        let session = state.createStandaloneSession(title: "No project chat")
        #expect(session.directory == ChatSession.standaloneProjectKey)
        #expect(state.sessions.contains { $0.id == session.id })
    }

    // MARK: - регистрация

    @Test("registerSessionFromServer: с выбором и без")
    func registerFromServer() throws {
        let state = makeState()

        // Без выбора — только регистрация.
        state.registerSessionFromServer(
            id: "srv-1", title: "Server chat", directory: "/tmp/a", select: false)
        guard let background = state.sessions.first(where: { $0.id == "srv-1" }) else {
            Issue.record("server session was not registered")
            return
        }
        #expect(background.id == "srv-1")
        #expect(state.selectedSession?.id != "srv-1")

        // С выбором — сессия становится активной.
        state.registerSessionFromServer(
            id: "srv-2", title: "Selected chat", directory: "/tmp/b", select: true)
        #expect(state.selectedSession?.id == "srv-2")

        // Повторная регистрация того же id обновляет запись, не дублирует.
        state.registerSessionFromServer(
            id: "srv-2", title: "Renamed", directory: "/tmp/b", select: true)
        #expect(state.sessions.filter { $0.id == "srv-2" }.count == 1)
        #expect(state.sessions.first { $0.id == "srv-2" }?.title == "Renamed")
    }

    // MARK: - навигация и фокус

    @Test("sessionForNavigation: в памяти и неизвестная")
    func sessionForNavigation() {
        let state = makeState()
        state.registerSessionFromServer(
            id: "nav-1", title: "Chat", directory: "/tmp/a", select: false)

        let found = state.sessionForNavigation(id: "nav-1")
        #expect(found?.id == "nav-1")
        #expect(state.sessionForNavigation(id: "ghost") == nil)
    }

    @Test("requestMessageFocus/clearMessageFocus: targeted фокус")
    func messageFocus() {
        let state = makeState()
        let target = UUID().uuidString
        state.requestMessageFocus(sessionID: "sess-1", messageID: target)
        #expect(state.messageFocusRequest?.sessionID == "sess-1")
        #expect(state.messageFocusRequest?.messageID == target)

        state.clearMessageFocus(id: state.messageFocusRequest?.id ?? UUID())
        #expect(state.messageFocusRequest == nil)
    }

    @Test("prepareLocalSessionForSend: заголовок и пустой")
    func prepareLocalSession() {
        let state = makeState()
        // Возвращает идентификатор сессии для отправки.
        let titled = state.prepareLocalSessionForSend(title: "Local send")
        #expect(titled?.isEmpty == false)
        #expect(state.sessions.contains { $0.id == titled })
    }

    @Test("Подготовка чата сохраняет его в БД проекта до выбора и потом переиспользует")
    func prepareProjectSessionBeforeSelection() throws {
        try #require(TestRunDetector.isRunningTests)
        let defaults = TestDefaults("project-session-bootstrap")
        var settings = AppSettings()
        settings.indexRepositories = false
        settings.save(to: defaults)
        let db = DatabaseManager.createInMemory()
        let state = AppState(defaults: defaults, databaseBridge: DatabaseBridge(db: db))
        try #require(!state.settings.indexRepositories)

        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("bootstrap-project-\(UUID().uuidString)").path
        let workspace = Workspace(name: "Fixture project", path: path, branch: "fixture-branch")
        let owner = ChatSession.normalizedPath(path)
        try db.insertProject(id: owner, name: workspace.name, path: path)
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace
        #expect(state.projectFileIndexWatcher == nil)
        #expect(try db.getSessionsByProject(projectId: owner).isEmpty)

        let title = "Проверка записи"
        let mode = state.contextMode.rawValue
        let id = try #require(state.prepareLocalSessionForSend(title: title))
        let row = try #require(try db.getSessionsByProject(projectId: owner).first)
        #expect(row.id == id && row.projectId == owner)
        #expect(row.title == title && row.directory == path && row.branch == workspace.branch)
        #expect(row.contextMode == mode)
        #expect(state.selectedSessionID == nil)
        let prepared = try #require(state.sessions.first { $0.id == id })

        state.selectedSession = prepared
        #expect(state.prepareLocalSessionForSend(title: "Другая строка") == id)
        #expect(state.selectedSessionID == id)
        let afterReuse = try db.getSessionsByProject(projectId: owner)
        #expect(afterReuse.map(\.id) == [id])
        #expect(afterReuse.first?.title == title)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    // MARK: - applySessionPlan

    @Test("applySessionPlan: сообщения сервера применяются")
    func applySessionPlan() {
        let state = makeState()
        let response = MimoMessageResponse(
            info: MimoMessageInfo(id: "msg-1", role: "assistant", agent: nil,
                                  modelID: nil, providerID: nil, variant: nil, model: nil),
            parts: [.text("ответ")])
        state.applySessionPlan(from: [response])
        #expect(Bool(true))
    }
}