import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Формат файлового индекса проекта")
struct FileIndexDiskFormatTests {
    @Test("Индекс переживает холодное открытие как строки SQLite, без файлового кэша")
    func fileIndexUsesCompactDBRows() throws {
        let root = try TestDatabaseScratch.directory("file-index-format")
        defer { TestDatabaseScratch.cleanup(root) }
        let project = root.appendingPathComponent("project", isDirectory: true)
        let sourceDir = project.appendingPathComponent("Sources", isDirectory: true)
        let storage = root.appendingPathComponent("storage", isDirectory: true)
        let databaseURL = storage.appendingPathComponent("file-index.sqlite")
        let files = FileManager.default
        try files.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try files.createDirectory(at: storage, withIntermediateDirectories: false)
        let text = String(repeating: "// Синтетическая строка с Unicode\n", count: 200)
        try text.write(to: sourceDir.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
        let records = [
            FileIndexRecord(path: "Sources/App.swift", hash: "synthetic-index-hash",
                            size: text.utf8.count, lastModified: 100, language: "swift", searchableText: text)
        ]
        defer { ProjectFileIndexStore.invalidate(projectPath: project.path) }
        let writer = DatabaseManager(preparingAt: databaseURL)
        defer { writer.disconnectForReset() }
        try #require(writer.db != nil)
        let filesBeforeIndexing = Set(try files.contentsOfDirectory(atPath: storage.path))
        ProjectFileIndexStore.save(projectPath: project.path, records: records, database: writer)
        writer.disconnectForReset()
        ProjectFileIndexStore.invalidate(projectPath: project.path)

        let reader = DatabaseManager(preparingAt: databaseURL)
        defer { reader.disconnectForReset() }
        let connection = try #require(reader.db)
        let restoredExactly = ProjectFileIndexStore.load(projectPath: project.path, database: reader) == records
        #expect(restoredExactly, "После холодного открытия запись должна совпасть с исходной")
        let table = ProjectFileIndexStore.tableName(projectPath: project.path)
        #expect(try connection.scalar("SELECT COUNT(*) FROM \(table)") as? Int64 == 1)
        let storedBytes = try #require(connection.scalar("SELECT length(text) FROM \(table)") as? Int64)
        #expect(storedBytes > 0 && storedBytes < Int64(text.utf8.count))
        let header = try Data(contentsOf: databaseURL, options: .mappedIfSafe).prefix(16)
        #expect(header == Data("SQLite format 3\0".utf8))
        #expect(try files.contentsOfDirectory(atPath: project.path) == ["Sources"])
        #expect(try files.contentsOfDirectory(atPath: sourceDir.path) == ["App.swift"])
        let filesAfterIndexing = Set(try files.contentsOfDirectory(atPath: storage.path))
        let sqliteSidecars = Set(["-wal", "-shm", "-journal"].map { databaseURL.lastPathComponent + $0 })
        #expect(filesAfterIndexing.subtracting(filesBeforeIndexing).isSubset(of: sqliteSidecars))
    }
}
