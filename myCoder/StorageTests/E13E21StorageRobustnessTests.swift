import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import MyCoderStorageTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage

/// E13 (Раздел 8 п.51) в редакции 2026-11-14: БАЗА ОДНА — данные каждого
/// проекта живут в единой глобальной базе `~/.mycoder/mycoder.db`
/// (проект на read-only/system-protected пути всё равно открывается — его
/// namespace создаётся в этой же базе, никакого per-project `project.db`).
/// E21 (Раздел 7 п.46): БД работает в WAL-режиме.
@MainActor
@Suite("E13/E21 — единая база + WAL journaling (Round 24)")
struct E13E21StorageRobustnessTests {

    private func makeTempBase() throws -> URL {
        let base = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("e13e21-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    // MARK: - E13: единая база (pure, deterministic)

    @Test("resolveDatabaseURL всегда указывает на единую глобальную базу")
    func resolveAlwaysPointsToSingleGlobalDatabase() {
        let home = URL(fileURLWithPath: "/tmp/home")
        let writable = ProjectDatabaseManager.resolveDatabaseURL(
            projectPath: "/Users/me/Work/MyApp", homeDirectory: home,
            attemptCreate: { _ in true })
        let readOnly = ProjectDatabaseManager.resolveDatabaseURL(
            projectPath: "/System/Protected/Path", homeDirectory: home,
            attemptCreate: { _ in false })
        #expect(writable.path == "/tmp/home/.mycoder/mycoder.db")
        #expect(readOnly.path == "/tmp/home/.mycoder/mycoder.db")
        #expect(writable == readOnly,
                "директива 2026-11-14: одна база для всех проектов")
    }

    @Test("currentDatabaseURL стабилен и уважает home")
    func currentDatabaseURLIsStable() throws {
        let home = URL(fileURLWithPath: "/tmp/home")
        let a = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        let b = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        #expect(a == b)
        // Кастомный home всегда уважается: `<home>/.mycoder/mycoder.db`.
        #expect(a.path == "/tmp/home/.mycoder/mycoder.db")
        // Реальный home под тестовым раннером изолируется во временный файл.
        if TestRunDetector.isRunningTests {
            let realHome = FileManager.default.homeDirectoryForCurrentUser
            let url = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: realHome)
            #expect(url.path.contains("mycoder-test-global.db"))
            if let path = ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"] {
                // The root exists but the returned database paths are merely
                // computed, so realpath only the actual root, never a nonexistent leaf.
                let pointer = try #require(path.withCString { realpath($0, nil) })
                defer { free(pointer) }
                let physical = String(cString: pointer)
                let lexical = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
                var spellings: Set<String> = [physical, lexical]
                if physical.hasPrefix("/private/tmp/") || physical.hasPrefix("/private/var/folders/") {
                    spellings.insert(String(physical.dropFirst("/private".count)))
                }
                func exactOwnedPath(_ value: URL, suffix: String) -> Bool {
                    let actual = value.standardizedFileURL.path
                    return spellings.contains { actual.utf8.elementsEqual(($0 + suffix).utf8) }
                }
                #expect(exactOwnedPath(url, suffix: "/mycoder-test-global.db"))
                let isolatedHome = ProjectDatabaseManager.defaultHomeDirectory
                #expect(exactOwnedPath(isolatedHome, suffix: "/mycoder-tests/default-home"))
                #expect(exactOwnedPath(ProjectDatabaseManager.currentDatabaseURL(homeDirectory: isolatedHome),
                    suffix: "/mycoder-tests/default-home/.mycoder/mycoder.db"))
            }
        }
    }

    // MARK: - E13: end-to-end на реальном read-only каталоге

    @Test("read-only проект открывается в единой базе без создания .mycoder в проекте")
    func readOnlyProjectOpensInSingleDatabase() throws {
        let base = try makeTempBase()
        let projectDir = base.appendingPathComponent("ro-project")
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                  ofItemAtPath: projectDir.path)
            try? FileManager.default.removeItem(at: base)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: projectDir.path)

        let manager = try ProjectDatabaseManager.open(projectPath: projectDir.path, homeDirectory: home)
        #expect(!FileManager.default.fileExists(
            atPath: projectDir.appendingPathComponent(".mycoder").path),
            "E13: open() не должен создавать .mycoder внутри read-only проекта")
        #expect(manager.databaseFileURL.path == ProjectDatabaseManager.currentDatabaseURL(
            homeDirectory: home).path,
            "БД проекта — единая глобальная база")
        #expect(FileManager.default.fileExists(atPath: manager.databaseFileURL.path),
                "файл единой базы должен существовать")
    }

    // MARK: - E21: WAL journal mode

    @Test("единая база открывается в WAL журнальном режиме")
    func projectDBUsesWAL() throws {
        let base = try makeTempBase()
        let projectDir = base.appendingPathComponent("wal-project")
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let manager = try ProjectDatabaseManager.open(projectPath: projectDir.path, homeDirectory: home)
        #expect(manager.journalMode == "wal",
                "единая база должна работать в WAL-режиме, got \(manager.journalMode ?? "nil")")
    }
}
