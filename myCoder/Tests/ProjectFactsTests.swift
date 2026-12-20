import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Книга улучшений, п. 9.1: числа в README/ТЗ не расходятся с кодом.
/// Факты генерирует `scripts/gen_project_facts.py --write`, тест падает, когда
/// `docs/project-facts.json` устарел (допуск ±5% на счётчики, модули — точно).
@Suite("Факты проекта в README/ТЗ (книга, п. 9.1)")
struct ProjectFactsTests {

    private struct Facts: Decodable {
        let modules: [String]
        let sourceFiles: Int
        let sourceLines: Int
        let testAttributes: Int
        let testSuites: Int
    }

    private func storedFacts() throws -> Facts {
        let data = try Data(contentsOf: RepoRoot.url.appendingPathComponent("docs/project-facts.json"))
        return try JSONDecoder().decode(Facts.self, from: data)
    }

    /// Пересчёт тех же чисел, что делает скрипт (без вызова shell из теста).
    private func liveModules() throws -> [String] {
        let text = try RepoRoot.sourceText("Package.swift")
        let regex = try NSRegularExpression(
            pattern: #"\.(?:target|executableTarget|testTarget)\(\s*name:\s*"([^"]+)""#)
        let range = NSRange(text.startIndex..., in: text)
        var names: [String] = []
        for match in regex.matches(in: text, range: range) {
            if let captured = Range(match.range(at: 1), in: text) {
                names.append(String(text[captured]))
            }
        }
        return Array(Set(names)).sorted()
    }

    private func liveSourceStats() throws -> (files: Int, lines: Int) {
        let root = RepoRoot.sourcesURL
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            return (0, 0)
        }
        var files = 0
        var lines = 0
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files += 1
            lines += try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).count
        }
        return (files, lines)
    }

    private func liveTestStats(in repository: URL = RepoRoot.url) throws -> (tests: Int, suites: Int) {
        let testRoot = repository.appendingPathComponent("myCoder", isDirectory: true).resolvingSymlinksInPath()
        guard let enumerator = FileManager.default.enumerator(at: testRoot, includingPropertiesForKeys: nil) else {
            return (0, 0)
        }
        let prefixCount = testRoot.pathComponents.count
        var tests = 0
        var suites = 0
        for case let url as URL in enumerator {
            if url.lastPathComponent == ".build" {
                enumerator.skipDescendants()
                continue
            }
            let parent = url.pathComponents.dropFirst(prefixCount).dropLast()
            guard url.pathExtension == "swift",
                  parent.contains(where: { $0.hasSuffix("Tests") }) else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            tests += text.components(separatedBy: "@Test").count - 1
            suites += text.components(separatedBy: "@Suite").count - 1
        }
        return (tests, suites)
    }

    private func withinFivePercent(_ live: Int, _ stored: Int) -> Bool {
        guard stored > 0 else { return live == 0 }
        return abs(live - stored) <= stored / 20
    }

    @Test("Тесты считаются только под myCoder, без .build и имён внешних папок")
    func testCountsStayInsideProjectSourceTree() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repository = temp.appendingPathComponent("OuterTests/myCoder")
        defer { try? FileManager.default.removeItem(at: temp) }

        let samples = [
            ("myCoder/ServicesTests/Nested/Real.swift", "@Suite @Test @Test"),
            ("myCoder/Subarea/CoreTests/Second.swift", "@Test"),
            ("myCoder/Sources/Regular.swift", "@Suite @Test"),
            (".build/checkouts/Dependency/Tests/Dependency.swift", "@Suite @Test"),
            ("myCoder/CoreTests/.build/checkouts/OtherTests/NestedBuild.swift", "@Suite @Test"),
            ("ExternalTests/External.swift", "@Suite @Test")
        ]
        for (path, input) in samples {
            let file = repository.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try input.write(to: file, atomically: true, encoding: .utf8)
        }

        let tests = try liveTestStats(in: repository)
        #expect(tests.tests == 3)
        #expect(tests.suites == 1)
    }

    @Test("Модули, файлы, строки и тесты совпадают с docs/project-facts.json")
    func factsMatchTheCode() throws {
        let stored = try storedFacts()
        #expect(try liveModules() == stored.modules,
                "структура модулей изменилась: обнови README/ТЗ и docs/project-facts.json (python3 scripts/gen_project_facts.py --write)")
        let sources = try liveSourceStats()
        #expect(withinFivePercent(sources.files, stored.sourceFiles),
                "файлов \(sources.files) против \(stored.sourceFiles) в README: перегенерируй факты")
        #expect(withinFivePercent(sources.lines, stored.sourceLines),
                "строк \(sources.lines) против \(stored.sourceLines): перегенерируй факты")
        let tests = try liveTestStats()
        #expect(withinFivePercent(tests.tests, stored.testAttributes),
                "@Test \(tests.tests) против \(stored.testAttributes): перегенерируй факты")
        #expect(withinFivePercent(tests.suites, stored.testSuites),
                "@Suite \(tests.suites) против \(stored.testSuites): перегенерируй факты")
    }
}
