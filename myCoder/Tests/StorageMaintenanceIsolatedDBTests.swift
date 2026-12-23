import Foundation
import Testing
@testable import myCoder
import MyCoderStorageTestSupport
import MyCoderTestSupport

/// Ветви `AppState+StorageMaintenance` с реальными сессиями projectDB через
/// DI-шов `homeDirectory` (изолированная БД в /tmp, не трогает ~/.mycoder).
/// Покрывают project-snapshot в loadStorageStats и обход архивации/удаления.
@MainActor
@Suite("Обслуживание хранилища — изолированная БД", .serialized)
struct StorageMaintenanceIsolatedDBTests {

    private func makeState(home: URL) -> AppState {
        AppState(defaults: TestDefaults("storage-iso"),
                 databaseBridge: DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home))
    }

    private func makeProject(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-iso-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("loadStorageStats: два проекта делят один размер базы, но не счётчики сессий")
    func loadStatsWithProjectSessions() throws {
        let home = try TestDatabaseScratch.directory("iso-stats-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let state = AppState(defaults: TestDefaults("storage-iso-stats"),
                             databaseBridge: DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home))
        let project = try makeProject("stats")
        defer { try? FileManager.default.removeItem(at: project) }

        let db = try TestDatabaseScratch.manager(forProjectPath: project.path, home: home)
        defer { ProjectDatabaseManager.evictProject(projectPath: project.path) }
        try db.insertSession(id: "s1", title: "Session", directory: project.path)
        try db.insertSession(id: "s2", title: "Archived", directory: project.path)
        try db.archiveSession(id: "s2")
        let otherProject = try makeProject("stats-other")
        defer { try? FileManager.default.removeItem(at: otherProject) } // Test-owned scratch.
        let otherDB = try TestDatabaseScratch.manager(forProjectPath: otherProject.path, home: home)
        defer { ProjectDatabaseManager.evictProject(projectPath: otherProject.path) }
        try otherDB.insertSession(id: "s3", title: "Other", directory: otherProject.path)

        let freshProject = try makeProject("stats-z-fresh")
        defer { try? FileManager.default.removeItem(at: freshProject) } // Test-owned scratch.
        defer { ProjectDatabaseManager.evictProject(projectPath: freshProject.path) }
        #expect(!ProjectDatabaseManager.hasExistingDatabase(projectPath: freshProject.path, homeDirectory: home))
        state.selectedWorkspace = Workspace(id: "ws", name: "P", path: project.path)
        state.workspaces = [
            Workspace(id: "ws-other", name: "Other", path: otherProject.path),
            Workspace(id: "ws-fresh", name: "Fresh", path: freshProject.path)
        ]
        // Pin a read snapshot on this fixture so the first DDL of the third
        // namespace must grow the WAL instead of recycling its frames.
        try db.db.execute("BEGIN DEFERRED")
        defer { try? db.db.execute("ROLLBACK") } // Release only this test's read snapshot.
        _ = try db.db.scalar("SELECT COUNT(*) FROM sqlite_schema")
        let bytesBeforeOpening = db.databaseFileSizeBytes()
        let stats = state.loadStorageStats(homeDirectory: home)
        let byProject = stats.sessionCountsByProject.first { $0.projectId == project.path }
        let byOtherProject = stats.sessionCountsByProject.first { $0.projectId == otherProject.path }
        let physicalBytes = db.databaseFileSizeBytes()
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: freshProject.path, homeDirectory: home))
        #expect(physicalBytes > bytesBeforeOpening)
        #expect(otherDB.databaseFileURL == db.databaseFileURL)
        #expect(stats.databaseSize == physicalBytes)
        #expect(byProject?.active == 1)
        #expect(byProject?.archived == 1)
        #expect(byOtherProject?.active == 1)
        #expect(byOtherProject?.archived == 0)
    }

    @Test("deleteArchivedSessions без явного home использует базу окна")
    func archiveAndDeleteWithProjectSessions() throws {
        let home = try TestDatabaseScratch.directory("iso-arch-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let state = makeState(home: home)
        let project = try makeProject("arch")
        defer { try? FileManager.default.removeItem(at: project) }

        let db = try TestDatabaseScratch.manager(forProjectPath: project.path, home: home)
        try db.insertSession(id: "old", title: "Old", directory: project.path)
        try db.archiveSession(id: "old")
        ProjectDatabaseManager.evictProject(projectPath: project.path)

        state.selectedWorkspace = Workspace(id: "ws", name: "P", path: project.path)
        state.archiveOldSessions(days: 3650, homeDirectory: home)
        let result = state.deleteArchivedSessions()
        #expect(result.committedChats == 1)
        #expect(result.failedScopes == 0)
    }

    @Test("deleteSessionsOlderThan: обход projectDB с данными (изолированный home)")
    func deleteOlderWithProjectSessions() throws {
        let home = try TestDatabaseScratch.directory("iso-older-home")
        defer { TestDatabaseScratch.cleanup(home) }
        let state = makeState(home: home)
        let project = try makeProject("older")
        defer { try? FileManager.default.removeItem(at: project) }

        let db = try TestDatabaseScratch.manager(forProjectPath: project.path, home: home)
        try db.insertSession(id: "old", title: "Old", directory: project.path)
        ProjectDatabaseManager.evictProject(projectPath: project.path)

        state.selectedWorkspace = Workspace(id: "ws", name: "P", path: project.path)
        let result = state.deleteSessionsOlderThan(days: 3650, homeDirectory: home)
        #expect(result.committedChats == 0)
        #expect(result.failedScopes == 0)
    }
}
