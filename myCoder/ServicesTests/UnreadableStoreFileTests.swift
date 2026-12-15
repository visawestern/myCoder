import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Аудит 2026-12-11, F29: нечитаемый файл целей не стирается следующим
/// сохранением, а откладывается рядом.
@Suite("F29: нечитаемый файл настроек сохраняется")
struct UnreadableStoreFileTests {

    @Test("Повреждённый файл целей откладывается, а не перезаписывается")
    func corruptGoalsFileIsKept() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("goals-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let url = GoalStore.storeURL(homeDirectory: home)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)

        #expect(GoalStore.load(homeDirectory: home).isEmpty)
        let siblings = try FileManager.default.contentsOfDirectory(
            atPath: url.deletingLastPathComponent().path)
        let kept = siblings.first { $0.hasPrefix(url.lastPathComponent + ".unreadable-") }
        let keptName = try #require(kept)
        let keptData = try Data(contentsOf: url.deletingLastPathComponent()
            .appendingPathComponent(keptName))
        #expect(String(decoding: keptData, as: UTF8.self) == "{ not json")
    }
}
