import Testing
import Foundation
import MyCoderStorageTestSupport
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage

/// E04 (FEATURE_TEST_REPORT): integrityCheck was never invoked on project open
/// — corruption went undetected and there was no restore-from-backup offer
/// (plan Раздел 8 п.48). Директива 2026-11-14: БАЗА ОДНА — правила проекта
/// живут в единой глобальной базе; проверка целостности относится к этому
/// файлу, а восстановление заменяет namespace проекта из бэкапа.
/// Тесты используют изолированный `home`, чтобы не трогать общую тестовую
/// базу.
@MainActor
@Suite("E04 — integrity check on open + restore from backup", .serialized)
struct E04ProjectOpenIntegrityTests {

    private struct IsolatedEnv {
        let projectPath: String
        let home: URL
        let base: URL
    }

    private func makeIsolatedEnv() throws -> IsolatedEnv {
        let base = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mimo-e04-tests-\(UUID().uuidString)")
        let projectDir = base.appendingPathComponent("proj")
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return IsolatedEnv(projectPath: projectDir.path, home: home, base: base)
    }

    private func globalDatabaseURL(_ env: IsolatedEnv) -> URL {
        ProjectDatabaseManager.currentDatabaseURL(homeDirectory: env.home)
    }

    private func writeGarbageOver(_ dbURL: URL) throws {
        try Data("this is not a sqlite database at all, definitely corrupt garbage".utf8)
            .write(to: dbURL, options: .atomic)
    }

    @Test("Healthy project reports ok at open")
    func healthyPasses() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }

        _ = try ProjectDatabaseManager.manager(forProjectPath: env.projectPath, homeDirectory: env.home)
        let result = ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home)
        #expect(result == .ok)
    }

    @Test("First open with no database file is not corruption")
    func firstOpenNoDatabaseIsOk() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }

        let result = ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home)
        #expect(result == .ok)
    }

    @Test("Corrupt database is detected at open")
    func corruptDetected() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }

        _ = try ProjectDatabaseManager.manager(forProjectPath: env.projectPath, homeDirectory: env.home)
        try writeGarbageOver(globalDatabaseURL(env))

        let result = ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home)
        guard case .corrupt = result else {
            Issue.record("expected .corrupt, got \(result)")
            return
        }
    }

    @Test("An existing empty file is not corruption")
    func emptyNewDatabaseIsOk() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }
        let url = globalDatabaseURL(env)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)

        #expect(ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home) == .ok)
    }

    @Test("A damaged schema page with the original SQLite header is not reported readable")
    func validMagicDoesNotHideDamagedSchema() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }
        let url = globalDatabaseURL(env)
        do {
            let fixture = try createSmallSchema(at: url)
            #expect(ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home) == .ok)
            #expect(fixture.readonly == false)
        }
        var bytes = try Data(contentsOf: url)
        try #require(bytes.count > 100)
        bytes[100] = 0
        try bytes.write(to: url, options: .atomic)

        let result = ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home)
        let reason = if case .corrupt(let message) = result { message } else { nil as String? }
        #expect(reason?.contains("SQLite schema read") == true)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test("A read blocked by a healthy file's lock never prompts a restore")
    func busyFileIsUnverified() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }
        let fixture = try createSmallSchema(at: globalDatabaseURL(env))
        try fixture.execute("BEGIN EXCLUSIVE")
        let locked = ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home)
        try fixture.execute("ROLLBACK")
        let reason = if case .unverified(let message) = locked { message } else { nil as String? }
        #expect(reason?.contains("SQLite schema read") == true)
        #expect(ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home) == .ok)
    }

    private func createSmallSchema(at url: URL) throws -> Connection {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fixture = try Connection(url.path)
        try fixture.execute("CREATE TABLE fixture(id INTEGER PRIMARY KEY)")
        return fixture
    }

    @Test("Restoring from the latest backup recovers a working namespace with data intact")
    func restoreRecoversData() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }

        // Seed a real session + message so we can verify data survives.
        let manager = try ProjectDatabaseManager.manager(forProjectPath: env.projectPath, homeDirectory: env.home)
        try manager.insertSession(id: "sess-1", title: "E04 seed", directory: env.projectPath)
        try manager.insertMessage(
            id: "msg-1", sessionId: "sess-1", role: "user",
            content: "original content"
        )
        let seeded = try manager.messageCount()

        // Backup, then wipe the namespace (simulates data loss).
        guard let backupURL = try ProjectAutoBackupLogic.createBackup(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ) else {
            Issue.record("createBackup returned nil")
            return
        }
        try ProjectNamespaceTransfer.dropNamespace(manager)

        let restored = try ProjectOpenIntegrity.restoreLatestBackup(
            projectPath: env.projectPath,
            homeDirectory: env.home
        )
        #expect(restored?.standardizedFileURL == backupURL.standardizedFileURL)
        #expect(ProjectOpenIntegrity.checkOnOpen(projectPath: env.projectPath, homeDirectory: env.home) == .ok)

        // The data is queryable again through a fresh connection.
        ProjectDatabaseManager.evictProject(projectPath: env.projectPath)
        let reopened = try ProjectDatabaseManager.manager(forProjectPath: env.projectPath, homeDirectory: env.home)
        #expect(try reopened.messageCount() == seeded)
    }

    @Test("Restore without any backup returns nil and does not crash")
    func restoreNoBackup() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }

        _ = try ProjectDatabaseManager.manager(forProjectPath: env.projectPath, homeDirectory: env.home)
        let restored = try ProjectOpenIntegrity.restoreLatestBackup(
            projectPath: env.projectPath,
            homeDirectory: env.home
        )
        #expect(restored == nil)
    }

    @Test("Restore evicts the pooled connection so the data is read fresh")
    func restoreEvictsPooledConnection() throws {
        let env = try makeIsolatedEnv()
        defer { try? FileManager.default.removeItem(at: env.base) }

        let manager = try ProjectDatabaseManager.manager(forProjectPath: env.projectPath, homeDirectory: env.home)
        try manager.insertSession(id: "sess-1", title: "E04 seed", directory: env.projectPath)
        _ = try ProjectAutoBackupLogic.createBackup(projectPath: env.projectPath)

        // The pooled entry from the first open survives, so it stays pooled up
        // to the restore.
        #expect(ProjectDatabaseManager.isPooled(projectPath: env.projectPath))
        _ = try ProjectOpenIntegrity.restoreLatestBackup(
            projectPath: env.projectPath,
            homeDirectory: env.home
        )
        #expect(!ProjectDatabaseManager.isPooled(projectPath: env.projectPath))
    }
}
