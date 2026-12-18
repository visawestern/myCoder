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

    @Test("Повторное открытие проекта с тем же путём и другим содержимым")
    func replacedProject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Store.swift")
        try "func oldStore() {}".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: url.path)
        try CodeIndexService.ensureIndexed(projectPath: root.path)
        try FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "func newStore() {}".write(to: url, atomically: true, encoding: .utf8)
        let refreshed = PointContextIndexLogic.records(projectPath: root.path)
        #expect(refreshed.first?.searchableText == "func newStore() {}")
        try CodeIndexService.ensureIndexed(projectPath: root.path, records: refreshed)
        let store = try CodeIndexStore.open(projectPath: root.path)
        #expect(try store.allActiveSymbols().map(\.name) == ["newStore"])
    }
}
