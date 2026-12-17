import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage

/// Книга улучшений, п. 1.6: индекс файлов не должен возвращать записи о
/// файлах, удалённых с диска мимо приложения.
@Suite("Сверка индекса файлов с диском (книга, п. 1.6)")
struct PointContextIndexLogicTests {

    @Test("Удалённый мимо приложения файл не возвращается и вычищается из индекса")
    func deletedFileIsDropped() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ptx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "struct A {}".write(to: root.appendingPathComponent("a.swift"), atomically: true, encoding: .utf8)
        try "struct B {}".write(to: root.appendingPathComponent("b.swift"), atomically: true, encoding: .utf8)

        let first = PointContextIndexLogic.records(projectPath: root.path)
        #expect(Set(first.map(\.path)) == ["a.swift", "b.swift"])

        try FileManager.default.removeItem(at: root.appendingPathComponent("a.swift"))
        let second = PointContextIndexLogic.records(projectPath: root.path)
        #expect(second.map(\.path) == ["b.swift"])
        // Сохранённый индекс тоже почищен: удалённый файл не вернётся следующим ходом.
        #expect(ProjectFileIndexStore.load(projectPath: root.path).map(\.path) == ["b.swift"])
    }
}
