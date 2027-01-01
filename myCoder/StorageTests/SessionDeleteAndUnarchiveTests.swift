import Testing
import Foundation
import MyCoderStorageTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage

/// Аудит 2026-12-11: удаление чата атомарно (F19), разархивирование чата
/// проекта меняет таблицу проекта, а не глобальную (F53).
@Suite("F19/F53: удаление и разархивирование чатов проекта")
struct SessionDeleteAndUnarchiveTests {

    @Test("unarchiveSession возвращает архивный чат проекта в список")
    func projectUnarchiveTouchesProjectTable() throws {
        let base = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("unarchive-\(UUID().uuidString)")
        let projectDir = base.appendingPathComponent("project")
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let manager = try ProjectDatabaseManager.open(projectPath: projectDir.path, homeDirectory: home)
        let id = "chat-\(UUID().uuidString)"
        try manager.insertSession(id: id, title: "t", directory: projectDir.path)
        try manager.archiveSession(id: id)
        #expect(try !manager.getAllSessions(includeArchived: false).contains { $0.id == id })
        try manager.unarchiveSession(id: id)
        #expect(try manager.getAllSessions(includeArchived: false).contains { $0.id == id })
        #expect(try manager.deleteSession(id: id))
        #expect(try !manager.hasSession(id: id))
    }
}
