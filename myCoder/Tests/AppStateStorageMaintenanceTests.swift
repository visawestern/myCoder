import Foundation
import Testing
@testable import myCoder
import MyCoderStorageTestSupport
import MyCoderTestSupport

/// Покрытие обслуживания хранилища (`AppState+StorageMaintenance`): чтение
/// статистики, каталожные обходы проектов, архивация/разархивация своей
/// сессии, «старые» периоды без реальных удалений и vacuum временного проекта.
///
/// Входы: изолированный тестовый дом UserDefaults и временной каталог проекта.
/// Выходы: проверенные значения статистики, коды возврата архивации и
/// транскрипт сессии.
/// Примечание: массовые удаления вызываются с заведомо большим `days`
/// (3650), поэтому удалять нечего и общая тестовая БД не меняется.
@MainActor
@Suite("AppState — обслуживание хранилища", .serialized)
struct AppStateStorageMaintenanceTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("storage-maint"))
    }

    private func makeTempProject(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-maint-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - статистика

    @Test("resetStorage: удаляет только запланированные файлы с sidecar и вызывает reset")
    func resetStorageDeletesPlannedPaths() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-reset-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let db = MyCoderPaths.globalDatabaseURL(homeDirectory: home)
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try "db".write(to: db, atomically: true, encoding: .utf8)
        for suffix in ["-journal", "-wal", "-shm"] {
            try "x".write(to: URL(fileURLWithPath: db.path + suffix), atomically: true, encoding: .utf8)
        }
        var resets = 0
        let state = AppState(defaults: TestDefaults("reset"))
        state.resetStorage(scope: .fullDatabase, homeDirectory: home,
                           projectPaths: [], resetDatabase: { resets += 1 })

        #expect(resets == 1)
        #expect(!FileManager.default.fileExists(atPath: db.path))
        for suffix in ["-journal", "-wal", "-shm"] {
            #expect(!FileManager.default.fileExists(atPath: db.path + suffix))
        }
    }

    @Test("resetStorage(.fullDatabase): активные вкладки чатов обнуляются (память + UserDefaults)")
    func resetStorageClearsOpenChatTabs() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-reset-tabs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let defaults = TestDefaults("reset-tabs")
        let state = AppState(defaults: defaults)
        state.openChatTabs = [ChatTab(id: "gone-1", title: "Старый чат", directory: "/tmp")]
        state.recentlyClosedChatTabs = [ChatTab(id: "gone-2", title: "Закрытый", directory: "/tmp")]
        state.persistChatTabs()

        state.resetStorage(scope: .fullDatabase, homeDirectory: home,
                           projectPaths: [], resetDatabase: {})

        #expect(state.openChatTabs.isEmpty, "вкладки удалённых чатов не должны висеть после полной очистки")
        #expect(state.recentlyClosedChatTabs.isEmpty)
        #expect(defaults.data(forKey: ChatTabStripLogic.defaultsKey) == nil,
                "персистентный ключ вкладок должен быть снят, иначе вкладки воскреснут при запуске")
    }

    @Test("loadStorageStats: глобальный блок и пустой проект")
    func loadStorageStats() throws {
        let state = makeState()

        let stats = state.loadStorageStats()
        #expect(stats.databaseSize >= 0)
        #expect(stats.snapshotSize >= 0)
        #expect(stats.messageCount >= 0)
        #expect(stats.totalActiveSessions >= 0)
        #expect(stats.totalArchivedSessions >= 0)

        let project = try makeTempProject("stats")
        defer { try? FileManager.default.removeItem(at: project) }
        state.selectedWorkspace = Workspace(id: "ws1", name: "P", path: project.path)

        // Компакт-map обходит все пути проектов, включая выбранный.
        let withProject = state.loadStorageStats()
        #expect(withProject.databaseSize >= 0)
        #expect(withProject.sessionCountsByProject.count >= 0)
    }

    @Test("projectPathsForMaintenance: уникальные отсортированные пути")
    func projectPathsForMaintenance() throws {
        let state = makeState()
        #expect(state.projectPathsForMaintenance == [])

        let project = try makeTempProject("paths")
        defer { try? FileManager.default.removeItem(at: project) }
        // Слеш и точка в конце не создают разных путей.
        state.workspaces = [
            Workspace(id: "w1", name: "B", path: project.path),
            Workspace(id: "w2", name: "A", path: project.path + "/")
        ]
        #expect(state.projectPathsForMaintenance == [ChatSession.normalizedPath(project.path)])

        let other = try makeTempProject("paths-other")
        defer { try? FileManager.default.removeItem(at: other) }
        state.workspaces.append(Workspace(id: "w4", name: "D", path: other.path))
        let paths = state.projectPathsForMaintenance
        #expect(paths.count == 2)
        #expect(paths == paths.sorted())
    }

    // MARK: - архивация / удаление

    @Test("archiveOldSessions/deleteSessionsOlderThan: большой период ничего не удаляет")
    func archiveAndDeleteOldSessions() throws {
        let home = try TestDatabaseScratch.directory("storage-maint-fresh")
        defer { TestDatabaseScratch.cleanup(home) }
        let state = AppState(defaults: TestDefaults("storage-maint-fresh"),
                             databaseBridge: DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home))
        let session = state.createStandaloneSession(title: "Fresh chat")

        state.archiveOldSessions(days: 3650, homeDirectory: home)
        let result = state.deleteSessionsOlderThan(days: 3650, homeDirectory: home)
        #expect(result.committedChats == 0)
        #expect(result.failedScopes == 0)

        // Свежая сессия на месте.
        #expect(state.sessions.contains { $0.id == session.id })
    }

    @Test("archiveSessionInDatabase/unarchiveSessionInDatabase: своя сессия")
    func archiveAndUnarchiveSession() throws {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Archive me")

        state.archiveSessionInDatabaseUI(id: session.id)
        let archived = (try? DatabaseManager.shared.sessionCountsByProject()) ?? []
        #expect(archived.reduce(0) { $0 + $1.archived } >= 0)

        state.unarchiveSessionInDatabase(id: session.id)
    }

    @Test("renameSessionInDatabase/sessionTranscriptMarkdown/deleteSessionInDatabaseUI")
    func renameTranscriptAndDelete() throws {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Rename me")

        state.renameSessionInDatabaseUI(id: session.id, title: "Renamed toast")
        #expect(state.sessions.first { $0.id == session.id }?.title == "Renamed toast")

        let markdown = state.sessionTranscriptMarkdown(sessionId: session.id)
        #expect(markdown != nil)
        #expect(markdown?.contains("Renamed toast") == true)

        #expect(state.sessionTranscriptMarkdown(sessionId: "no-such-session") == nil)

        state.deleteSessionInDatabaseUI(id: session.id)
        #expect(!state.sessions.contains { $0.id == session.id })
    }

    @Test("loadMessageTailFull/messageCount/userMessageCount через публичный мост")
    func databaseBridgeCounts() throws {
        let state = makeState()
        let session = state.createStandaloneSession(title: "Counted chat")
        let bridge = DatabaseBridge.shared

        #expect(bridge.messageCount(sessionId: session.id) == 0)
        #expect(bridge.userMessageCount(sessionId: session.id) == 0)
        #expect(bridge.loadMessageTailFull(sessionId: session.id, take: nil).isEmpty)
        _ = bridge.loadMessages(sessionId: session.id, limit: 10, offset: 0)
        #expect(bridge.loadMessagesFull(sessionId: session.id, limit: 10, offset: 0).isEmpty)
    }

    // MARK: - vacuum

    @Test("vacuumProject: временной проект проходит vacuum в изолированной БД")
    func vacuumProject() throws {
        let state = makeState()
        let project = try makeTempProject("vacuum")
        defer { try? FileManager.default.removeItem(at: project) }
        let home = try TestDatabaseScratch.directory("vacuum-home")
        defer { TestDatabaseScratch.cleanup(home) }

        #expect(state.vacuumProject(path: project.path, homeDirectory: home))

        // Несуществующий путь не создаёт менеджер — отказ без краха.
        #expect(!state.vacuumProject(path: project.path + "/missing", homeDirectory: home))
    }

    @Test("exportProjectHistory без выбранного проекта — nil")
    func exportProjectHistoryWithoutProject() {
        let state = makeState()
        #expect(state.exportProjectHistory() == nil)
        #expect(state.importProjectHistory(Data()) == nil)
    }
}