import Foundation
import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Директива владельца 2026-12-13: `<project>/.mycoder` больше не существует.
/// Индекс файлов, чеклист, снапшоты и граф кода живут строками в основной базе
/// (`~/.mycoder/mycoder.db`) в namespace проекта. Тест фиксирует и отсутствие
/// папки, и реальное хранение (строки/сжатие), а не «файл переименовали».
@Suite("Project storage — только основная БД", .serialized)
struct DBOnlyProjectStorageTests {

    private func makeProject() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("dbonly-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Sources", isDirectory: true),
            withIntermediateDirectories: true
        )
        try Data("struct App {}\n".utf8)
            .write(to: root.appendingPathComponent("Sources/App.swift"))
        return root
    }

    private func cleanup(_ root: URL) {
        try? FileManager.default.removeItem(at: root)
    }

    private func hasMimoDir(_ root: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".mycoder").path
        )
    }

    @Test("Открытие проекта не создаёт .mycoder, namespace есть в основной БД")
    func openingProjectCreatesNoFolder() throws {
        let root = try makeProject()
        defer { cleanup(root) }

        _ = try ProjectDatabaseManager.manager(forProjectPath: root.path)

        #expect(!hasMimoDir(root), "open() не должен создавать <project>/.mycoder")
        #expect(ProjectDatabaseManager.hasExistingDatabase(projectPath: root.path, homeDirectory: ProjectDatabaseManager.defaultHomeDirectory))
    }

    @Test("Файловый индекс — строки в БД, текст сжат, file_index.json не пишется")
    func fileIndexUsesCompactDBRows() throws {
        let root = try makeProject()
        defer { cleanup(root) }

        let text = String(repeating: "let value = 42\n", count: 200)
        let records = [
            FileIndexRecord(
                path: "Sources/App.swift",
                hash: "hash-1",
                size: text.utf8.count,
                lastModified: 100,
                language: "swift",
                searchableText: text
            )
        ]
        ProjectFileIndexStore.save(projectPath: root.path, records: records)

        #expect(!hasMimoDir(root), "индекс не должен создавать .mycoder")
        #expect(!FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".mycoder/file_index.json").path))
        #expect(ProjectFileIndexStore.load(projectPath: root.path) == records)

        let table = ProjectFileIndexStore.tableName(projectPath: root.path)
        let db = try #require(DatabaseManager.shared.db)
        let rows = try db.scalar("SELECT COUNT(*) FROM \(table)") as? Int64
        #expect(rows == 1, "ожидалась одна строка индекса, got \(String(describing: rows))")
        let storedBytes = try db.scalar("SELECT length(text) FROM \(table)") as? Int64
        let rawBytes = Int64(text.utf8.count)
        #expect((storedBytes ?? rawBytes) < rawBytes,
                "searchableText должен храниться сжатым: \(String(describing: storedBytes)) из \(rawBytes)")
    }

    @Test("Старый file_index.json игнорируется: переноса/чтения с диска нет")
    func legacyFileIndexIsIgnored() throws {
        let root = try makeProject()
        defer { cleanup(root) }

        let legacyDir = root.appendingPathComponent(".mycoder", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacy = legacyDir.appendingPathComponent("file_index.json")
        let snapshot = ProjectFileIndexSnapshot(
            projectPath: root.path,
            records: [FileIndexRecord(path: "Sources/App.swift", hash: "old",
                                      size: 1, lastModified: 1, language: "swift")]
        )
        try JSONEncoder().encode(snapshot).write(to: legacy)

        #expect(ProjectFileIndexStore.load(projectPath: root.path).isEmpty,
                "старый JSON не должен импортироваться")
    }

    @Test("Чеклист проекта — строки в БД, todos.json не создаётся")
    func todosUseDBRows() async throws {
        let root = try makeProject()
        defer { cleanup(root) }

        let executor = ProjectWebToolExecutor(
            projectRoot: root.path,
            sessionId: "s1",
            accessLevel: .fullAccess,
            isProjectless: false
        )
        let result = await executor.execute(WebToolCall(
            name: "todo_write",
            arguments: ["todos": #"[{"id":"1","content":"DB only","status":"pending"}]"#]
        ))
        #expect(result.hasPrefix("ok"), "todo_write: \(result)")
        #expect(!hasMimoDir(root), "чеклист не должен создавать .mycoder")

        let table = ProjectTodoStore.tableName(projectPath: root.path, sessionID: "s1",
                                               isProjectless: false)
        let db = try #require(DatabaseManager.shared.db)
        let rows = try db.scalar("SELECT COUNT(*) FROM \(table)") as? Int64
        #expect(rows == 1)

        let reloaded = ProjectWebToolExecutor(
            projectRoot: root.path,
            sessionId: "s1",
            accessLevel: .fullAccess,
            isProjectless: false
        )
        #expect(reloaded.loadTodoItems().first?["content"] as? String == "DB only")
    }

    @Test("Снапшот — BLOB в БД, каталог snapshots/ не создаётся")
    func snapshotUsesDB() throws {
        let root = try makeProject()
        defer { cleanup(root) }
        let file = root.appendingPathComponent("Sources/App.swift")
        let original = try Data(contentsOf: file)

        let manager = try ProjectSnapshotManager(projectPath: root.path)
        let id = try manager.snapshotFile(at: file.path, operation: "edit", sessionId: "s1")
        #expect(!hasMimoDir(root), "снапшот не должен создавать .mycoder")
        #expect(manager.snapshotsSizeBytes() > 0)

        try Data("changed\n".utf8).write(to: file)
        try manager.restoreFromSnapshot(snapshotId: id)
        #expect(try Data(contentsOf: file) == original)
        #expect(!hasMimoDir(root))
    }

    @Test("Граф кода — префиксные таблицы основной БД, code_index.sqlite не создаётся")
    func codeIndexUsesMainDB() throws {
        let root = try makeProject()
        defer { cleanup(root) }

        let store = try CodeIndexStore.open(projectPath: root.path)
        #expect(store.tablePrefix.hasPrefix("p_"))
        #expect(!hasMimoDir(root), "граф не должен создавать .mycoder")
        #expect(!FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".mycoder/code_index.sqlite").path))

        let counts = try store.counts()
        #expect(counts.files == 0)
    }
}
