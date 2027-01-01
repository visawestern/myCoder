import Foundation
import MyCoderStorageTestSupport
import Testing

@testable import MyCoderStorage

/// Тесты модуля Storage (раунд 2 модулизации).
struct StorageSmokeTests {

    private func tempProject() throws -> String {
        let dir = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mycoder-storage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    @Test("Todo: save → recordTodoChange → undo возвращает предыдущий список")
    func todoSaveUndoRoundTrip() throws {
        let root = try tempProject()
        defer {
            ProjectDatabaseManager.evictProject(projectPath: root)
            try? FileManager.default.removeItem(atPath: root)
        }
        let session = "todo-\(UUID().uuidString)"
        let first = [["id": "1", "content": "Первый", "status": "pending"]]
        let second = [["id": "2", "content": "Второй", "status": "in_progress"]]

        try ProjectTodoStore.saveItems(first, projectPath: root, sessionID: session,
                                       isProjectless: true)
        #expect(ProjectTodoStore.loadItems(
            projectPath: root, sessionID: session, isProjectless: true
        ).first?["content"] as? String == "Первый")

        let undo = try ProjectUndoManager(projectPath: root)
        let previousData = try JSONSerialization.data(withJSONObject: first)
        try undo.recordTodoChange(sessionId: session, previousTodosJSON: previousData, projectless: true)
        try ProjectTodoStore.saveItems(second, projectPath: root, sessionID: session,
                                       isProjectless: true)
        #expect(ProjectTodoStore.loadItems(
            projectPath: root, sessionID: session, isProjectless: true
        ).first?["content"] as? String == "Второй")

        #expect(try undo.undoMostRecent(sessionId: session))
        let restored = ProjectTodoStore.loadItems(
            projectPath: root, sessionID: session, isProjectless: true)
        #expect(restored.first?["content"] as? String == "Первый")
    }

    @Test("Префикс namespace детерминирован и валиден")
    func namespacePrefixDeterministic() {
        let a = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: "/tmp/some/project")
        let b = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: "/tmp/some/project")
        #expect(a == b)
        #expect(ProjectDatabaseManager.isValidNamespacePrefix(a))
        #expect(a != ProjectDatabaseManager.resolveNamespacePrefix(projectPath: "/tmp/other/project"))
    }
}
