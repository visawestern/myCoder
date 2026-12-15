import Foundation
import Testing
@testable import MyCoderCore

/// Непокрытые ветви `ProjectFileIndexLogic.language(forExtension:)` (все языки)
/// и `ProjectIndexStatus.label` (все статусы). Чистая логика.
@Suite("Логика индекса файлов — граничные ветви")
struct ProjectFileIndexLogicEdgeTests {

    @Test("language(forExtension): все языки и дефолт")
    func languageForExtension() {
        let expected: [String: String] = [
            "swift": "swift", "py": "python", "js": "javascript", "mjs": "javascript",
            "cjs": "javascript", "ts": "typescript", "tsx": "typescript", "json": "json",
            "md": "markdown", "markdown": "markdown", "yml": "yaml", "yaml": "yaml",
            "sh": "shell", "bash": "shell", "c": "c", "h": "c", "cpp": "cpp",
            "cc": "cpp", "hpp": "cpp", "rs": "rust", "go": "go", "java": "java", "rb": "ruby",
            "XYZ": "xyz"
        ]
        for (ext, lang) in expected {
            #expect(ProjectFileIndexLogic.language(forExtension: ext) == lang, "расширение \(ext)")
        }
    }

    @Test("ProjectIndexStatus.label: все статусы")
    func statusLabels() {
        #expect(ProjectIndexStatus.idle.label == "Idle")
        #expect(ProjectIndexStatus.indexing(done: 2, total: 5).label == "Indexing: 2/5 files")
        #expect(ProjectIndexStatus.upToDate(fileCount: 7).label == "Up to date (7 files)")
        #expect(ProjectIndexStatus.error("boom").label == "Error: boom")
    }

    @Test("computeDelta: неизменённые записи не дают дельты")
    func computeDeltaNoChanges() {
        let rec = FileIndexRecord(path: "a.swift", hash: "h", size: 1,
                                  lastModified: 1_700_000_000, language: "swift")
        let delta = ProjectFileIndexLogic.computeDelta(current: [rec], scanned: [rec])
        #expect(delta.toUpsert.isEmpty)
        #expect(delta.toRemove.isEmpty)
    }
}
