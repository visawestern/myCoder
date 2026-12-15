import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("IDX-03 persistent project-file search")
struct ProjectFileSearchLogicTests {
    private func record(_ path: String, _ text: String) -> FileIndexRecord {
        FileIndexRecord(
            path: path,
            hash: "hash-\(path)",
            size: text.utf8.count,
            lastModified: 1,
            language: "swift",
            searchableText: text
        )
    }

    @Test("file search returns content matches ranked before path-only matches")
    func contentMatchesAreRanked() {
        let records = [
            record("Sources/Auth.swift", "func refreshAccessToken() { /* token */ }"),
            record("Docs/token-notes.md", "deployment notes"),
            record("Sources/Other.swift", "func unrelated() {}")
        ]
        let matches = ProjectFileSearchLogic.search(query: "access token", records: records)
        #expect(matches.map(\.path) == ["Sources/Auth.swift"])
    }

    @Test("file search tie-breaks equal scores by path and respects limit")
    func equalScoreTieBreak() {
        let records = [
            record("Sources/Zeta.swift", "other"),
            record("Sources/Alpha.swift", "other")
        ]
        // Оба path-only совпадения ("Sources" в пути) — равный score 1.
        let results = ProjectFileSearchLogic.search(query: "Sources", records: records)
        #expect(results.count == 2)
        #expect(results.first?.path == "Sources/Alpha.swift")
        #expect(ProjectFileSearchLogic.search(query: "Sources", records: records, limit: 1).count == 1)
        #expect(ProjectFileSearchLogic.search(query: "Sources", records: records, limit: 0).isEmpty)
    }

    @Test("file search ignores empty/whitespace queries and never returns binary records")
    func emptyAndBinaryQueriesAreSafe() {
        let binary = FileIndexRecord(
            path: "Assets/logo.bin",
            hash: "bin",
            size: 4,
            lastModified: 1,
            language: "binary",
            searchableText: nil
        )
        #expect(ProjectFileSearchLogic.search(query: "   ", records: [binary]).isEmpty)
        #expect(ProjectFileSearchLogic.search(query: "logo", records: [binary]).isEmpty)
    }
}
