import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Шестой батч: SkillRegistryManager.updateAvailable (изолированный
/// homeDirectory) и MarkdownMediaSegmentLogic.segments. Чистая логика с DI.
@Suite("Почти полное покрытие — шестой батч")
struct NearFullCoverTests6 {

    private func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agent-reg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("updateAvailable: версия отличается и catalog не пуст")
    func skillUpdateAvailable() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let record = InstalledSkillRecord(id: "s1", version: "1.0", installedAt: Date(),
                                          source: "mimo", isEnabled: true, path: "/tmp/s1")
        try SkillRegistryManager.save([record], homeDirectory: home)

        #expect(SkillRegistryManager.updateAvailable(for: "s1", catalogVersion: "2.0",
                                                             homeDirectory: home))
        #expect(!SkillRegistryManager.updateAvailable(for: "s1", catalogVersion: "1.0",
                                                              homeDirectory: home))
        #expect(!SkillRegistryManager.updateAvailable(for: "s1", catalogVersion: "",
                                                              homeDirectory: home))
        #expect(!SkillRegistryManager.updateAvailable(for: "missing", catalogVersion: "2.0",
                                                              homeDirectory: home))
    }

    @Test("MarkdownMediaSegmentLogic.segments: текст, код и изображения")
    func markdownMediaSegments() {
        let text = """
        Before text
        ![alt](https://example.test/a.png)
        ```swift
        let x = 1
        ```
        After ![b](b.jpg) end
        """
        let segments = MarkdownMediaSegmentLogic.segments(from: text)
        #expect(!segments.isEmpty)
        let prose = MarkdownMediaSegmentLogic.proseTexts(from: text)
        #expect(prose.contains { $0.contains("Before text") })
    }
}
