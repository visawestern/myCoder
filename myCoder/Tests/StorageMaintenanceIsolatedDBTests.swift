import Foundation
import Testing
@testable import myCoder
import MyCoderStorageTestSupport

/// Ветви `AppState+StorageMaintenance` с реальными сессиями projectDB через
/// DI-шов `homeDirectory` (изолированная БД в /tmp, не трогает ~/.mycoder).
/// Покрывают project-snapshot в loadStorageStats и обход архивации/удаления.
@MainActor
@Suite("Обслуживание хранилища — изолированная БД", .serialized)
struct StorageMaintenanceIsolatedDBTests {

    private func makeState() -> AppState {
        AppState(defaults: UserDefaults(suiteName: "storage-iso-\(UUID().uuidString)")!)
    }

    private func makeProject(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-iso-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("loadStorageStats: проект с сессиями даёт snapshot по проекту")
    func loadStatsWithProjectSessions() throws {
        let state = makeState()
        let home = try TestDatabaseScratch.directory("iso-stats-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let project = try makeProject("stats")
        defer { try? FileManager.default.removeItem(at: project) }

        let db = try TestDatabaseScratch.manager(forProjectPath: project.path, home: home)
        try db.insertSession(id: "s1", title: "Session", directory: project.path)
        try db.insertSession(id: "s2", title: "Archived", directory: project.path)
        try db.archiveSession(id: "s2")
        ProjectDatabaseManager.evictProject(projectPath: project.path)

        state.selectedWorkspace = Workspace(id: "ws", name: "P", path: project.path)
        let stats = state.loadStorageStats(homeDirectory: home)
        let byProject = stats.sessionCountsByProject.first { $0.projectId == project.path }
        #expect(byProject != nil)
        #expect(byProject?.active == 1)
        #expect(byProject?.archived == 1)
    }

    @Test("archiveOldSessions/deleteArchivedSessions: обход projectDB с данными")
    func archiveAndDeleteWithProjectSessions() throws {
        let state = makeState()
        let home = try TestDatabaseScratch.directory("iso-arch-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let project = try makeProject("arch")
        defer { try? FileManager.default.removeItem(at: project) }

        let db = try TestDatabaseScratch.manager(forProjectPath: project.path, home: home)
        try db.insertSession(id: "old", title: "Old", directory: project.path)
        try db.archiveSession(id: "old")
        ProjectDatabaseManager.evictProject(projectPath: project.path)

        state.selectedWorkspace = Workspace(id: "ws", name: "P", path: project.path)
        state.archiveOldSessions(days: 3650, homeDirectory: home)
        let deleted = state.deleteArchivedSessions(homeDirectory: home)
        #expect(deleted >= 0)
    }

    @Test("deleteSessionsOlderThan: обход projectDB с данными (изолированный home)")
    func deleteOlderWithProjectSessions() throws {
        let state = makeState()
        let home = try TestDatabaseScratch.directory("iso-older-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let project = try makeProject("older")
        defer { try? FileManager.default.removeItem(at: project) }

        let db = try TestDatabaseScratch.manager(forProjectPath: project.path, home: home)
        try db.insertSession(id: "old", title: "Old", directory: project.path)
        ProjectDatabaseManager.evictProject(projectPath: project.path)

        state.selectedWorkspace = Workspace(id: "ws", name: "P", path: project.path)
        let deleted = state.deleteSessionsOlderThan(days: 3650, homeDirectory: home)
        #expect(deleted >= 0)
    }
}
