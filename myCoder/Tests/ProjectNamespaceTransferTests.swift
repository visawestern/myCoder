import Foundation
import Testing
import SQLite
@testable import myCoder

/// TDD для `ProjectNamespaceTransfer` (единая база, директива 2026-11-14):
/// экспорт namespace в бэкап, восстановление, физическое удаление при
/// удалении проекта и оценка размера.
@MainActor
@Suite("Project namespace transfer — экспорт/импорт/дроп/размер", .serialized)
struct ProjectNamespaceTransferTests {

    private struct Env {
        let projectPath: String
        let home: URL
        let base: URL
    }

    private func makeEnv(name: String) throws -> Env {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-ns-\(name)-\(UUID().uuidString)")
        let projectDir = base.appendingPathComponent("proj")
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return Env(projectPath: projectDir.path, home: home, base: base)
    }

    private func seed(_ env: Env) throws -> ProjectDatabaseManager {
        let manager = try ProjectDatabaseManager.manager(
            forProjectPath: env.projectPath,
            homeDirectory: env.home
        )
        try manager.insertSession(id: "s1", title: "T", directory: env.projectPath)
        try manager.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "x")
        return manager
    }

    @Test("export создаёт файл бэкапа с данными проекта")
    func exportCreatesBackupFile() throws {
        let env = try makeEnv(name: "export")
        defer { try? FileManager.default.removeItem(at: env.base) }
        _ = try seed(env)

        let backupURL = env.base.appendingPathComponent("backup.db")
        let manager = try ProjectDatabaseManager.manager(
            forProjectPath: env.projectPath,
            homeDirectory: env.home
        )
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)

        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        let backupDB = try Connection(backupURL.path, readonly: true)
        let count = (try? backupDB.scalar("SELECT count(*) FROM \(manager.tableName(base: "sessions"))")) as? Int64 ?? 0
        #expect(count == 1)
    }

    @Test("replace восстанавливает данные после dropNamespace")
    func replaceRestoresAfterDrop() throws {
        let env = try makeEnv(name: "replace")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)

        let backupURL = env.base.appendingPathComponent("backup.db")
        try ProjectNamespaceTransfer.export(manager: manager, to: backupURL)

        // «Потеря» данных: дроп namespace.
        try ProjectNamespaceTransfer.dropNamespace(manager)
        #expect(!ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))

        // Восстановление.
        try ProjectNamespaceTransfer.replace(from: backupURL, into: manager)
        #expect(ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))
        #expect(try manager.messageCount() == 1)
        #expect(try manager.sessionCount() == 1)
    }

    @Test("dropNamespace удаляет все таблицы проекта")
    func dropRemovesEverything() throws {
        let env = try makeEnv(name: "drop")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try seed(env)
        #expect(ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))

        try ProjectNamespaceTransfer.dropNamespace(manager)
        #expect(!ProjectDatabaseManager.hasExistingDatabase(
            projectPath: env.projectPath,
            homeDirectory: env.home
        ))
        // После физического удаления таблиц методы чтения недоступны —
        // данные проекта действительно очищены (проверено выше).
    }

    @Test("estimatedSizeBytes отражает наличие данных")
    func sizeEstimatesDataPresence() throws {
        let env = try makeEnv(name: "size")
        defer { try? FileManager.default.removeItem(at: env.base) }
        let manager = try ProjectDatabaseManager.manager(
            forProjectPath: env.projectPath,
            homeDirectory: env.home
        )
        let before = try ProjectNamespaceTransfer.estimatedSizeBytes(manager)

        try manager.insertSession(id: "s1", title: "T", directory: env.projectPath)
        let after = try ProjectNamespaceTransfer.estimatedSizeBytes(manager)

        // Устойчиво к dbstat (пустые таблицы могут занимать страницы):
        // после добавления данных размер не меньше, чем до.
        #expect(after >= before)
        #expect(after > 0)
    }
}

@Suite("NamespaceTransfer SQL hardening — LIKE escape и quoted identifiers")
struct ProjectNamespaceTransferHardeningTests {

    @Test("likePattern экранирует % и _ префикса, суффикс остаётся wildcard'ом")
    func likePatternEscapesWildcards() {
        #expect(ProjectNamespaceTransfer.likePattern(forPrefix: "ns_ab") == "ns\\_ab_%")
        #expect(ProjectNamespaceTransfer.likePattern(forPrefix: "a%b\\c") == "a\\%b\\\\c_%")
        #expect(ProjectNamespaceTransfer.likePattern(forPrefix: "plain") == "plain_%")
    }

    @Test("quotedIdentifier оборачивает и удваивает внутренние кавычки")
    func quotedIdentifierQuotes() {
        #expect(ProjectNamespaceTransfer.quotedIdentifier("messages") == "\"messages\"")
        #expect(ProjectNamespaceTransfer.quotedIdentifier("we\"ird") == "\"we\"\"ird\"")
    }
}
