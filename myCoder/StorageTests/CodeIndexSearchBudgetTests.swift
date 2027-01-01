import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Поиск по графу обновляет только отсутствующий или устаревший индекс")
struct CodeIndexSearchBudgetTests {

    @Test("Неизменный хеш не обновляет mtime графа при повторном поиске")
    func searchIndexesOnlyEmptyStore() throws {
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = "Marker.swift"
        let text = "struct UnchangedMarker {}"
        try text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let store = try CodeIndexStore.open(projectPath: root.path)
        let records = ProjectFileScanner.scan(root: root.path)
        let first = try CodeIndexService.search(projectPath: root.path, query: "UnchangedMarker", records: records)
        #expect(!first.isEmpty)
        // A full index pass would touch this row even if it skipped parsing the file.
        try store.touch(path: path, mtime: 123)
        let again = try CodeIndexService.search(projectPath: root.path, query: "UnchangedMarker", records: records)
        #expect(!again.isEmpty)
        #expect(try store.fileState(path: path)?.mtime == 123)
    }

    @Test("Пустой индекс без текстовых кандидатов не пытается писать")
    func emptyIndexStaysReadOnlyWithoutCandidates() throws {
        try withFixture { fixture in
            let unavailable = FileIndexRecord(path: "opaque.swift", hash: "opaque", size: 3,
                                              lastModified: 1, language: "swift", searchableText: nil)
            let blank = FileIndexRecord(path: "blank.swift", hash: "blank", size: 0,
                                        lastModified: 1, language: "swift", searchableText: "")
            try fixture.store.db.execute("PRAGMA query_only=ON")
            #expect(try fixture.search("MissingMarker", records: []).isEmpty)
            #expect(try fixture.search("MissingMarker", records: [unavailable, blank]).isEmpty)
            #expect(try fixture.store.counts().files == 0)
        }
    }

    @Test("Первый поиск строит граф, повторный читает его без записи")
    func initialBuildThenWarmSymbolSearch() throws {
        try withFixture { fixture in
            let record = try fixture.write("final class AuditSearchMarker {}\n")
            #expect(try fixture.store.counts().files == 0)
            let first = try fixture.search("AuditSearchMarker", records: [record])
            #expect(first.map(\.symbol.name) == ["AuditSearchMarker"])
            #expect(first.first?.symbol.path == record.path)
            #expect(first.first?.neighbors.contains { $0.edge == .declares && $0.path == record.path } == true)
            let before = try fixture.store.counts()
            #expect(before.files == 1)
            #expect(before.symbols == 1)
            #expect(before.edges > 0)
            try fixture.store.db.execute("PRAGMA query_only=ON")
            for _ in 0..<2 {
                #expect(try fixture.search("AuditSearchMarker", records: [record]) == first)
            }
            #expect(try fixture.store.counts() == before)
        }
    }

    @Test("Проиндексированный файл без символов не запускает запись при каждом поиске")
    func warmCommentOnlyFileStaysReadOnly() throws {
        try withFixture { fixture in
            let record = try fixture.write("// There are intentionally no declarations.\n")
            #expect(try fixture.search("MissingMarker", records: [record]).isEmpty)
            let before = try fixture.store.counts()
            #expect(before.files == 1)
            #expect(before.symbols == 0)
            #expect(before.staleFiles == 0)
            try fixture.store.db.execute("PRAGMA query_only=ON")
            for _ in 0..<2 {
                #expect(try fixture.search("MissingMarker", records: [record]).isEmpty)
            }
            #expect(try fixture.store.counts() == before)
        }
    }

    @Test("Изменение хэша при том же размере обновляет символы")
    func changedDigestUpdatesResults() throws {
        try withFixture { fixture in
            let original = try fixture.write("final class AlphaMarker {}\n")
            #expect(try fixture.search("AlphaMarker", records: [original]).map(\.symbol.name) == ["AlphaMarker"])
            let changed = try fixture.write("final class OmegaMarker {}\n")
            #expect(changed.size == original.size)
            #expect(changed.hash != original.hash)
            #expect(try fixture.search("OmegaMarker", records: [changed]).map(\.symbol.name) == ["OmegaMarker"])
            #expect(try fixture.search("AlphaMarker", records: [changed]).isEmpty)
            #expect(try fixture.store.fileStates()[changed.path]?.hash == changed.hash)
        }
    }

    @Test("Пометка файла как устаревшего восстанавливает его даже при том же хэше")
    func staleFlagRefreshesUnchangedFile() throws {
        try withFixture { fixture in
            let record = try fixture.write("final class StaleSearchMarker {}\n")
            let before = try fixture.search("StaleSearchMarker", records: [record])
            #expect(before.map(\.symbol.name) == ["StaleSearchMarker"])
            try fixture.store.markStale(paths: [record.path])
            #expect(try fixture.store.counts().staleFiles == 1)
            #expect(try fixture.store.fileStates()[record.path]?.hash == record.hash)
            #expect(try fixture.store.search(query: "StaleSearchMarker").isEmpty)
            #expect(try fixture.search("StaleSearchMarker", records: [record]) == before)
            #expect(try fixture.store.counts().staleFiles == 0)
        }
    }

    @Test("Неудачная проверка состояния базы не выдаёт пустой результат как успешный")
    func failedCountsAreNotHealthyWarm() throws {
        try withFixture { fixture in
            let record = try fixture.write("final class ExistingMarker {}\n")
            #expect(try fixture.search("ExistingMarker", records: [record]).count == 1)
            try fixture.store.db.execute("DROP TABLE \(fixture.store.tablePrefix)_code_edges")
            #expect(throws: SQLite.Result.self) {
                try fixture.search("MissingMarker", records: [record])
            }
        }
    }

    private func withFixture(_ run: (Fixture) throws -> Void) throws {
        let root = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mycoder-search-audit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let prefix = "p_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let store = try CodeIndexStore(db: Connection(.inMemory), tablePrefix: prefix)
        try store.createSchema()
        try run(Fixture(root: root, store: store))
    }

    private struct Fixture {
        let root: URL
        let store: CodeIndexStore

        func write(_ text: String) throws -> FileIndexRecord {
            let path = "Audit.swift"
            let url = root.appendingPathComponent(path)
            let data = Data(text.utf8)
            try data.write(to: url, options: .atomic)
            let date = try #require(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            return FileIndexRecord(path: path, hash: ProjectFileScanner.hash(of: data), size: data.count,
                                   lastModified: date.timeIntervalSince1970, language: "swift", searchableText: text)
        }

        func search(_ query: String, records: [FileIndexRecord]) throws -> [CodeSearchHit] {
            try CodeIndexService.search(store: store, projectPath: root.path, query: query, records: records)
        }
    }
}
