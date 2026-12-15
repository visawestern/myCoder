import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// TDD для `ProjectTableNamespace`: единая глобальная БД
/// (`~/.mycoder/mycoder.db`) вместо per-project файла — на каждый проект
/// набор таблиц с общим префиксом (директива 2026-11-14).
@Suite("Project table namespace — одна база, таблицы на проект")
struct ProjectTableNamespaceTests {

    @Test("tableName добавляет префикс проекта к базовому имени")
    func tableNameIsPrefixed() {
        let name = ProjectTableNamespace.tableName(projectID: "/Users/u/proj", base: "sessions")
        #expect(name.hasPrefix("p_"))
        #expect(name.hasSuffix("_sessions"))
        #expect(name.contains("sessions"))
    }

    @Test("префикс стабилен для одного пути")
    func prefixIsStable() {
        let a = ProjectTableNamespace.tablePrefix(projectID: "/Users/u/proj")
        let b = ProjectTableNamespace.tablePrefix(projectID: "/Users/u/proj")
        #expect(a == b)
    }

    @Test("разные пути дают разные префиксы")
    func differentProjectsDiffer() {
        let a = ProjectTableNamespace.tablePrefix(projectID: "/Users/u/alpha")
        let b = ProjectTableNamespace.tablePrefix(projectID: "/Users/u/beta")
        #expect(a != b)
    }

    @Test("префикс безопасен для SQL: только латиница/цифры/подчёркивание")
    func prefixIsSqlSafe() {
        let prefix = ProjectTableNamespace.tablePrefix(
            projectID: "/Users/вася/мой проект (1)!@#$%^&*"
        )
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        #expect(prefix.unicodeScalars.allSatisfy { allowed.contains($0) })
        #expect(prefix.hasPrefix("p_"))
    }

    @Test("пустой проектID даёт непустой префикс")
    func emptyProjectIDYieldsNonEmpty() {
        #expect(!ProjectTableNamespace.tablePrefix(projectID: "").isEmpty)
    }

    @Test("tableName для разных баз в одном проекте различается")
    func differentBasesDifferWithinProject() {
        let sessions = ProjectTableNamespace.tableName(projectID: "/u/p", base: "sessions")
        let messages = ProjectTableNamespace.tableName(projectID: "/u/p", base: "messages")
        #expect(sessions != messages)
    }
}
