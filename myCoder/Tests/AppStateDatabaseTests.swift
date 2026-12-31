import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport
import MyCoderStorageTestSupport

/// Покрытие `AppState+Database` (DatabaseManager-интеграция AppState):
/// createOrUpdateProject + loadProjectsFromDatabase (маппинг в workspaces),
/// loadSessionsFromDatabase (standalone-ключ → standalone-список; неизвестный
/// id → fallback; реальный проект → мердж с сохранением standalone + tasks;
/// устаревшая селекция → guard не применяет), createSessionInDatabase
/// (проект резолвится / не резолвится), archiveSessionInDatabase,
/// toggleProjectPin, ключи провайдеров (save/get/delete через UserDefaults,
/// по паттерну SendRoutingTests с cleanup), searchMessagesInDatabase,
/// loadUsageDataPoints (пустые сторы), initializeDatabase (полный цикл),
/// StorageStats-форматтеры, CustomProvider.getSecureAPIKey (apiKeyStore-ветка
/// и plain-фолбэк).
@MainActor
@Suite("AppState — Database-интеграция", .serialized)
struct AppStateDatabaseTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("db"))
    }

    private func tempProjectRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-db-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        ProjectDatabaseManager.evictProject(projectPath: root.path)
        return root
    }

    // MARK: - projects

    @Test("createOrUpdateProject + loadProjectsFromDatabase: БД → workspaces")
    func projectsRoundTrip() async throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }

        state.createOrUpdateProject(id: "proj-1", name: "One", path: root.path,
                                    gitRemote: "git@example.com:o/r.git",
                                    gitBranch: "develop")

        await state.loadProjectsFromDatabase()

        let workspace = try #require(state.workspaces.first { $0.id == "proj-1" })
        #expect(workspace.name == "One")
        #expect(workspace.path == root.path)
        #expect(workspace.branch == "develop", "gitBranch приехал в workspace")
    }

    @Test("Project hydration reads the same owner's SQLite registry as its workspace list")
    func projectHydrationUsesOwningRegistry() async throws {
        let first = DatabaseBridge(db: .createInMemory())
        let second = DatabaseBridge(db: .createInMemory())
        let a = AppState(defaults: TestDefaults("registry-a"), databaseBridge: first)
        let b = AppState(defaults: TestDefaults("registry-b"), databaseBridge: second)
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-registry-\(UUID())").path
        let entryA = ProjectRegistryEntry(path: path, name: "Project A")
        let entryB = ProjectRegistryEntry(path: path, name: "Project B")
        try ProjectRegistryStore.replace([entryA], store: first.db)
        try ProjectRegistryStore.replace([entryB], store: second.db)

        await a.loadProjectsFromDatabase()
        await b.loadProjectsFromDatabase()

        #expect(a.workspaces.map(\.name) == ["Project A"])
        #expect(b.workspaces.map(\.name) == ["Project B"])
        #expect(a.projectRegistryEntries.map(\.id) == [entryA.id])
        #expect(b.projectRegistryEntries.map(\.id) == [entryA.id])
        #expect(a.projectRegistryEntries.map(\.name) == ["Project A"])
        #expect(b.projectRegistryEntries.map(\.name) == ["Project B"])
    }

    @Test("toggleProjectPin: повторный вызов не роняет состояние")
    func togglePin() async throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        state.createOrUpdateProject(id: "proj-pin", name: "P", path: root.path)

        state.toggleProjectPin(projectId: "proj-pin")
        state.toggleProjectPin(projectId: "proj-pin")

        // Проект по-прежнему на месте после двойного toggle.
        await state.loadProjectsFromDatabase()
        #expect(state.workspaces.contains { $0.id == "proj-pin" })
    }

    // MARK: - sessions

    @Test("loadSessionsFromDatabase: standalone-ключ — только standalone")
    func loadSessionsStandaloneKey() async {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Solo")
        _ = session

        await state.loadSessionsFromDatabase(projectId: ChatSession.standaloneProjectKey)

        #expect(state.sessions.contains { $0.title == "Solo" })
    }

    @Test("loadSessionsFromDatabase: неизвестный проект — fallback standalone")
    func loadSessionsUnknownProject() async {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Kept")
        _ = session

        await state.loadSessionsFromDatabase(projectId: "no-such-project")

        #expect(state.sessions.contains { $0.title == "Kept" },
                "незнакомый id не стирает список — идут standalone-строки")
    }

    @Test("loadSessionsFromDatabase: проект + standalone — мердж, standalone целы")
    func loadSessionsMergesStandalone() async throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        let workspace = try #require(state.addWorkspace(path: root.path))
        // Standalone-чат, созданный ДО загрузки проектных сессий.
        state.createStandaloneSession(title: "Kept solo")
        // Проектная сессия в БД.
        DatabaseBridge.shared.createSession(
            id: "db-s1", projectId: workspace.path, title: "Project chat",
            directory: root.path, branch: nil)

        await state.loadSessionsFromDatabase(projectId: workspace.id)

        #expect(state.sessions.contains { $0.title == "Project chat" })
        #expect(state.sessions.contains { $0.title == "Kept solo" },
                "standalone пережил загрузку проектных строк (аудит 2026-09-09)")
        // Сессии проекта стали задачами workspace.
        #expect(state.workspaces.first { $0.id == workspace.id }?.tasks.count == 1)
    }

    @Test("loadSessionsFromDatabase: устаревшая селекция — guard не применяет")
    func loadSessionsStaleSelection() async throws {
        let state = makeState()
        let rootA = try tempProjectRoot()
        let rootB = try tempProjectRoot()
        defer {
            try? FileManager.default.removeItem(atPath: rootA.path)
            try? FileManager.default.removeItem(atPath: rootB.path)
        }
        let wsA = try #require(state.addWorkspace(path: rootA.path))
        state.addWorkspace(path: rootB.path)
        // Выбран проект B; грузим сессии A — переключатель не должен применить.
        DatabaseBridge.shared.createSession(
            id: "db-a1", projectId: rootA.path, title: "A chat",
            directory: rootA.path, branch: nil)

        await state.loadSessionsFromDatabase(projectId: wsA.id)

        #expect(!state.sessions.contains { $0.title == "A chat" },
                "список чужого проекта не затирает текущий выбор")
    }

    @Test("Background standalone and unknown loads do not replace the project's visible chats",
          arguments: [ChatSession.standaloneProjectKey, "removed-project"])
    func backgroundStandaloneRefreshKeepsProjectRows(projectID: String) async throws {
        let scratch = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let bridgeA = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: scratch.appendingPathComponent("a"))
        let bridgeB = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: scratch.appendingPathComponent("b"))
        let a = AppState(defaults: TestDefaults("navigation-a"), databaseBridge: bridgeA)
        let b = AppState(defaults: TestDefaults("navigation-b"), databaseBridge: bridgeB)
        let project = Workspace(id: "project-a", name: "A", path: scratch.appendingPathComponent("navigation-a").path)
        let first = ChatSession(id: "same-id", title: "A project chat", directory: project.path)
        let second = ChatSession(id: "same-id", title: "B standalone chat",
                                 directory: ChatSession.standaloneProjectKey)
        bridgeA.createSession(id: "standalone", projectId: ChatSession.standaloneProjectKey,
                              title: "A standalone", directory: ChatSession.standaloneProjectKey)
        bridgeB.createSession(id: second.id, projectId: ChatSession.standaloneProjectKey,
                              title: second.title, directory: second.directory)
        a.workspaces = [project]
        a.selectWorkspace(project, reloadSessions: false)
        a.sessions = [first]
        a.selectedSession = first
        b.sessions = [second]
        b.selectedSession = second

        await a.loadSessionsFromDatabase(projectId: projectID)

        #expect(a.sessions.map(\.title) == [first.title])
        #expect(a.selectedSession?.title == first.title)
        #expect(a.sidebarProjectlessSessions.map(\.title) == ["A standalone"])
        #expect(b.sessions.map(\.title) == [second.title])
        #expect(b.selectedSession?.title == second.title)

        await b.loadSessionsFromDatabase(projectId: projectID)
        #expect(b.sessions.map(\.title) == [second.title])
        #expect(b.sidebarProjectlessSessions.map(\.title) == [second.title])
    }

    @Test("Returning to a project rejects a load queued by an earlier selection")
    func queuedWorkspaceLoadRequiresItsOriginalSelection() async throws {
        let scratch = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: scratch)
        let state = AppState(defaults: TestDefaults("navigation-return"), databaseBridge: bridge)
        let a = Workspace(id: "same-project", name: "A", path: scratch.appendingPathComponent("navigation-original").path)
        let b = Workspace(id: "other-project", name: "B", path: scratch.appendingPathComponent("navigation-other").path)
        let relinked = Workspace(id: a.id, name: a.name, path: scratch.appendingPathComponent("navigation-relinked").path)
        bridge.upsertProject(id: a.path, name: a.name, path: a.path)
        bridge.createSession(id: "stored", projectId: a.path, title: "Stored", directory: a.path)
        state.workspaces = [a, b]
        state.selectWorkspace(a, reloadSessions: false)
        let firstSelection = state.tabs.workspaceSelectionGeneration
        state.selectWorkspace(b, reloadSessions: false)
        state.selectWorkspace(a, reloadSessions: false)
        state.sessions = [ChatSession(id: "live", title: "Current UI", directory: a.path)]

        await state.loadSessionsFromDatabase(projectId: a.id, selectionGeneration: firstSelection)
        #expect(state.sessions.map(\.id) == ["live"])
        #expect(state.sidebarProjectSessions[a.id] == nil)

        let currentSelection = state.tabs.workspaceSelectionGeneration
        await state.loadSessionsFromDatabase(projectId: a.id, selectionGeneration: currentSelection)
        #expect(state.sessions.map(\.id) == ["stored"])
        #expect(state.sidebarProjectSessions[a.id]?.map(\.id) == ["stored"])

        state.selectWorkspace(relinked, reloadSessions: false)
        state.sessions = [ChatSession(id: "new-path", title: "Relinked UI", directory: relinked.path)]
        await state.loadSessionsFromDatabase(projectId: a.id)
        #expect(state.sessions.map(\.id) == ["new-path"])
    }

    @Test("createSessionInDatabase: проект резолвится — сессия в БД")
    func createSessionResolved() async throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        let workspace = try #require(state.addWorkspace(path: root.path))

        state.createSessionInDatabase(id: "made-1", projectId: workspace.path,
                                      title: "Made", directory: root.path)
        // Task на перезагрузку сессий — ждём применения.
        for _ in 0..<50 {
            if state.sessions.contains(where: { $0.id == "made-1" }) { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(state.sessions.contains { $0.id == "made-1" })
    }

    @Test("createSessionInDatabase: путь не резолвится — отказ без краша")
    func createSessionUnresolved() {
        let state = makeState()
        // Ни одного workspace: routing-path не резолвится → ранний return.
        state.createSessionInDatabase(id: "ghost", projectId: "unknown-project",
                                      title: "Ghost", directory: "/tmp")
        #expect(!state.sessions.contains { $0.id == "ghost" })
    }

    @Test("archiveSessionInDatabase: архив + вычистка из памяти")
    func archiveSession() throws {
        let state = makeState()
        let session = state.createStandaloneSession(title: "To archive")
        _ = session

        state.archiveSessionInDatabase(id: session.id)

        #expect(!state.sessions.contains { $0.id == session.id })
    }

    // MARK: - provider keys

    @Test("ключи провайдера: save → get → delete (isolated supplied SQLite credential owner)")
    func providerKeys() throws {
        let credentials = try OwnedProviderCredentialFixture()
        let other = try OwnedProviderCredentialFixture()
        // Remaining AppState prefs still use the genuine TestDefaults fixture.
        // This atom removes global credential reads/writes, not that separate CF preflight.
        let state = AppState(defaults: TestDefaults("db-credential-owner"), databaseBridge: credentials.bridge)
        let providerID = "db-keys-\(UUID().uuidString.prefix(8))"

        state.saveProviderAPIKey(providerId: providerID, apiKey: "secret-123")
        #expect(state.getProviderAPIKey(providerId: providerID) == "secret-123")
        #expect(other.bridge.getProviderAPIKey(providerId: providerID) == nil)

        state.deleteProviderAPIKey(providerId: providerID)
        #expect(state.getProviderAPIKey(providerId: providerID) == nil)

        // CustomProvider.getSecureAPIKey: apiKeyStore-ветка и plain-фолбэк.
        state.saveProviderAPIKey(providerId: providerID, apiKey: "apiKeyStore-one")
        defer { state.deleteProviderAPIKey(providerId: providerID) }
        let storedOnly = CustomProvider(id: providerID, name: "K", type: .openAI,
                                          baseURL: "https://x/v1", apiKey: "", models: [])
        #expect(storedOnly.getSecureAPIKey(in: credentials.bridge) == "apiKeyStore-one")
        #expect(storedOnly.getSecureAPIKey(in: other.bridge) == nil)

        let plainOnly = CustomProvider(id: "plain-\(UUID().uuidString.prefix(8))",
                                       name: "P", type: .openAI,
                                       baseURL: "https://x/v1", apiKey: "plain-key",
                                       models: [])
        #expect(plainOnly.getSecureAPIKey(in: credentials.bridge) == "plain-key", "фолбэк на plain")

        let empty = CustomProvider(id: "empty-\(UUID().uuidString.prefix(8))",
                                   name: "E", type: .openAI,
                                   baseURL: "https://x/v1", apiKey: "", models: [])
        #expect(empty.getSecureAPIKey(in: credentials.bridge) == nil)
    }

    // MARK: - search

    @Test("searchMessagesInDatabase: FTS-хит по сиду сессии")
    func searchMessages() {
        let state = makeState()
        let marker = "ftsdb\(UUID().uuidString.prefix(8))"
        let chatId = "search-\(UUID().uuidString.prefix(8))"
        DatabaseBridge.shared.createSession(
            id: chatId, projectId: ChatSession.standaloneProjectKey,
            title: "Search chat", directory: ChatSession.standaloneProjectKey)
        var message = Message(id: "m-\(chatId)", role: .user, content: marker)
        message.isFinished = true
        DatabaseBridge.shared.saveMessage(message, sessionId: chatId)

        // db.searchMessages отдаёт id СООБЩЕНИЙ (не сессий) — хит по нашему сиду.
        #expect(state.searchMessagesInDatabase(query: marker) == ["m-\(chatId)"])
        #expect(state.searchMessagesInDatabase(query: "  ").isEmpty,
                "пустой запрос — пусто")
    }

    // MARK: - usage

    @Test("loadUsageDataPoints: пустые сторы — пустой список")
    func usageEmpty() throws {
        let state = makeState()
        // Изолированная in-memory БД вместо реальной DatabaseManager.shared,
        // куда в полном прогоне пишут другие тесты.
        let db = DatabaseManager.createInMemory()
        #expect(state.loadUsageDataPoints(database: db).isEmpty)
    }

    // MARK: - initializeDatabase

    @Test("initializeDatabase: полный цикл без падения")
    func initializeFullCycle() async throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        state.createOrUpdateProject(id: "init-proj", name: "Init", path: root.path)

        await state.initializeDatabase()

        #expect(state.workspaces.contains { $0.id == "init-proj" },
                "проект пережил инициализацию БД")
    }

    // MARK: - StorageStats

    @Test("StorageStats: форматтеры размеров и счётчики")
    func storageStatsFormatters() {
        let stats = StorageStats(
            databaseSize: 1024 * 1024,
            snapshotSize: 512,
            messageCount: 10,
            sessionCountsByProject: [("p1", active: 3, archived: 2), ("p2", active: 1, archived: 0)]
        )
        #expect(stats.databaseSizeFormatted.contains("MB") || stats.databaseSizeFormatted.contains("1"))
        #expect(!stats.totalSizeFormatted.isEmpty)
        #expect(stats.totalActiveSessions == 4)
        #expect(stats.totalArchivedSessions == 2)
    }
}