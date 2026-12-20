import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Сверка контекста с диском (1.6)")
struct ContextDiskReconciliationTests {
    @Test("Удаление последнего файла убирает и fallback, и символы, и связи из базы")
    func deletedLastFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Aquarium.swift")
        try "func fish() {}\nfunc aquarium() { fish() }".write(to: url, atomically: true, encoding: .utf8)
        let records = PointContextIndexLogic.records(projectPath: root.path)
        let board = ContextBoardBuilder.build(projectPath: root.path, records: records)
        let store = try CodeIndexStore.open(projectPath: root.path)
        try CodeIndexService.ensureIndexed(projectPath: root.path, records: records)
        #expect(try store.counts().symbols >= 2)
        let old = ImpactReport(triggers: [], affected: try store.allActiveSymbols(),
                               dependents: [], fates: [], order: [], questions: ["Aquarium.swift?"],
                               refs: [TaskReference(path: "Aquarium.swift", symbol: nil,
                                                    startLine: 1, endLine: 2, why: "test")])
        try FileManager.default.removeItem(at: url)
        let pack = TurnContextCompiler.compile(
            message: "aquarium", board: board, projectRoot: root.path,
            records: records, impact: old, focusFiles: ["Aquarium.swift"])
        #expect(!pack.text.contains("Aquarium.swift"))
        #expect(!pack.text.contains("Связи и решение по каждой"))
        #expect(pack.citations.isEmpty)
        let persisted = try store.counts()
        #expect(persisted.files == 0)
        #expect(persisted.symbols == 0)
        #expect(persisted.edges == 0)
        #expect(PointContextIndexLogic.records(projectPath: root.path).isEmpty)
        #expect(ProjectFileIndexStore.load(projectPath: root.path).isEmpty)
    }

    @Test("Новый каталог на прежнем пути, размер и mtime файла не изменились")
    func replacedProject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Store.swift")
        try "func oldStore() {}".write(to: url, atomically: true, encoding: .utf8)
        let stamp = Date(timeIntervalSince1970: 100)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        try CodeIndexService.ensureIndexed(projectPath: root.path)
        let before = try #require(PointContextIndexLogic.records(projectPath: root.path).first)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "func newStore() {}".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
        let refreshed = PointContextIndexLogic.records(projectPath: root.path)
        #expect(refreshed.first?.lastModified == before.lastModified)
        #expect(refreshed.first?.size == before.size)
        #expect(refreshed.first?.hash != before.hash)
        #expect(refreshed.first?.searchableText == "func newStore() {}")
        try CodeIndexService.ensureIndexed(projectPath: root.path, records: refreshed)
        let store = try CodeIndexStore.open(projectPath: root.path)
        #expect(try store.allActiveSymbols().map(\.name) == ["newStore"])
    }

    @Test("Переименование без событий наблюдателя, удаление и запись на месте со старым mtime")
    func restoredIndex() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { _ = AppLog.attempt("Remove context fixture") { try manager.removeItem(at: root) } }
        let kept = root.appendingPathComponent("Stream.swift")
        let moved = root.appendingPathComponent("OldPond.swift")
        let deleted = root.appendingPathComponent("Tanks.swift")
        let stamp = Date(timeIntervalSince1970: 100)
        try "func amber() {}".write(to: kept, atomically: false, encoding: .utf8)
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: kept.path)
        try "func pond() {}".write(to: moved, atomically: false, encoding: .utf8)
        try "func fish() {}".write(to: deleted, atomically: false, encoding: .utf8)
        try CodeIndexService.ensureIndexed(projectPath: root.path)
        let old = PointContextIndexLogic.records(projectPath: root.path)
        try "func coral() {}".write(to: kept, atomically: false, encoding: .utf8)
        try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: kept.path)
        let changed = PointContextIndexLogic.reconciled(old, projectPath: root.path)
        #expect(changed.first { $0.path == "Stream.swift" }?.searchableText == "func coral() {}")
        try manager.moveItem(at: moved, to: root.appendingPathComponent("NewPond.swift"))
        try manager.removeItem(at: deleted)
        ProjectFileIndexStore.invalidate(projectPath: root.path)
        let live = PointContextIndexLogic.records(projectPath: root.path)
        #expect(live.map(\.path) == ["NewPond.swift", "Stream.swift"])
        #expect(ProjectFileIndexStore.load(projectPath: root.path) == live)
        try CodeIndexService.ensureIndexed(projectPath: root.path, records: live)
        let store = try CodeIndexStore.open(projectPath: root.path)
        #expect(try store.allActiveSymbols().map(\.name).sorted() == ["coral", "pond"])
    }
}
