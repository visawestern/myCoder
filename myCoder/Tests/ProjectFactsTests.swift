import Testing
import Foundation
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

    private struct Manifest: Decodable {
        struct Target: Decodable { let name: String }
        let targets: [Target]
    }

    /// SwiftPM вычисляет цели, в том числе имена из переменных и условные ветки.
    private func liveModules(in repository: URL = RepoRoot.url) throws -> [String] {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-package-facts-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let swift = Process()
        swift.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        swift.arguments = ["swift", "package", "--package-path", repository.path,
                           "--scratch-path", scratch.appendingPathComponent("build").path,
                           "--cache-path", scratch.appendingPathComponent("cache").path,
                           "--config-path", scratch.appendingPathComponent("config").path,
                           "--security-path", scratch.appendingPathComponent("security").path,
                           "--manifest-cache", "none", "dump-package"]
        var environment = ProcessInfo.processInfo.environment
        // A focused test run prunes the package graph; facts describe every target.
        environment.removeValue(forKey: "MYCODER_SCOPED_TEST_TARGET")
        environment["GIT_ALLOW_PROTOCOL"] = ""
        swift.environment = environment
        let output = Pipe()
        swift.standardOutput = output
        try swift.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        swift.waitUntilExit()
        guard swift.terminationStatus == 0 else {
            throw NSError(domain: "ProjectFactsTests.SwiftPM", code: Int(swift.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "swift package dump-package failed"])
        }
        return try JSONDecoder().decode(Manifest.self, from: data).targets.map(\.name).sorted()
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

    @Test("В список целей входят вычисленные имена, но не комментарии манифеста")
    func computedTargetsAreReadFromEvaluatedManifest() throws {
        let repository = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-manifest-fixture-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repository) }
        try """
        // swift-tools-version: 5.9
        import PackageDescription
        let computedName = "Generated" + "Target"
        let package = Package(name: "FactsFixture", targets: [
            .target(name: "PlainTarget"),
            .target(name: computedName)
            // .target(name: "CommentedTarget")
        ])
        """.write(to: repository.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        #expect(try liveModules(in: repository) == ["GeneratedTarget", "PlainTarget"])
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
