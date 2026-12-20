import Foundation
import Testing
@testable import MyCoderLint

/// Enforced Coding Standards: каждое правило проверено с двух сторон —
/// ловит нарушение и принимает compliant-код. Трещотка проверена на рост,
/// уменьшение и на новый файл.
@Suite("myCoder lint — coding standards")
struct MyCoderLintTests {

    private func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
    }

    // MARK: - file-max-lines

    @Test func fileLengthRejects601Lines() {
        let source = Array(repeating: "// x", count: 601)
        let result = LintRules.fileLength(path: "A.swift", lines: source)
        #expect(result.count == 1)
        #expect(result.first?.rule == "file-max-lines")
    }

    @Test func fileLengthAcceptsExactly600() {
        #expect(LintRules.fileLength(
            path: "A.swift", lines: Array(repeating: "// x", count: 600)).isEmpty)
    }

    // MARK: - function-contract

    @Test func undocumentedFunctionIsReported() {
        let result = LintRules.functionContracts(
            path: "A.swift", lines: lines("func doWork() -> Int { 1 }"))
        #expect(result.count == 1)
        #expect(result.first?.message.contains("doWork") == true)
    }

    @Test func fullContractIsAccepted() {
        let text = """
        /// - Input: value.
        /// - Output: doubled value.
        /// - What: doubles.
        /// - Dependencies: none.
        func double(_ value: Int) -> Int { value * 2 }
        """
        #expect(LintRules.functionContracts(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func attributesBetweenDocAndFunctionAreSkipped() {
        let text = """
        /// - Input: none. Output: none. What: runs. Dependencies: none.
        @MainActor
        func run() {}
        """
        #expect(LintRules.functionContracts(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func funcInsideCommentIsNotADeclaration() {
        #expect(LintRules.functionContracts(
            path: "A.swift", lines: lines("// func fake() {}")).isEmpty)
    }

    @Test func funcInsideMultilineStringIsNotADeclaration() {
        let text = "let prompt = \"\"\"\nfunc fake() {}\n\"\"\""
        #expect(LintRules.functionContracts(path: "A.swift", lines: lines(text)).isEmpty)
    }

    // MARK: - ui-hardcoded-cyrillic

    @Test func rawCyrillicLiteralIsReported() {
        let result = LintRules.uiCyrillic(
            path: "myCoder/Sources/Views/A.swift", lines: lines("let title = \"Привет\""))
        #expect(result.count == 1)
    }

    @Test func localizedLiteralIsAccepted() {
        #expect(LintRules.uiCyrillic(
            path: "myCoder/Sources/Views/A.swift",
            lines: lines("let title = L.t(\"Привет\")")).isEmpty)
    }

    @Test func cyrillicInCommentIsIgnored() {
        #expect(LintRules.uiCyrillic(
            path: "myCoder/Sources/Views/A.swift",
            lines: lines("// \"Привет\" — пример")).isEmpty)
    }

    // MARK: - unchecked-sendable

    @Test func uncheckedSendableWithoutLockIsReported() {
        let result = LintRules.uncheckedSendable(
            path: "A.swift", lines: lines("final class Box: @unchecked Sendable {}"))
        #expect(result.count == 1)
    }

    @Test func uncheckedSendableWithLockIsAccepted() {
        let text = "final class Box: @unchecked Sendable {\n    let lock = NSLock()\n}"
        #expect(LintRules.uncheckedSendable(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func uncheckedSendableWithOnlyMainQueueCallIsReported() {
        let text = "final class Box: @unchecked Sendable {\n    func f() { DispatchQueue.main.async {} }\n}"
        #expect(LintRules.uncheckedSendable(path: "A.swift", lines: lines(text)).count == 1)
    }

    @Test func uncheckedSendableWithSerialQueueIsAccepted() {
        let text = "final class Box: @unchecked Sendable {\n    let queue = DispatchQueue(label: \"box\")\n}"
        #expect(LintRules.uncheckedSendable(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func uncheckedSendableInsideStringLiteralIsIgnored() {
        let text = "let rule = \"\"\"\nno @unchecked Sendable without real synchronization\n\"\"\""
        #expect(LintRules.uncheckedSendable(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func lockMentionedInCommentIsNotEvidence() {
        let text = "// NSLock would help here\nfinal class Box: @unchecked Sendable {}"
        #expect(LintRules.uncheckedSendable(path: "A.swift", lines: lines(text)).count == 1)
    }

    // MARK: - process singletons (книга, п. 3.4)

    @Test func unjustifiedSharedIsReported() {
        let text = "final class Store {\n    static let shared = Store()\n}"
        let result = LintRules.processSingletons(path: "A.swift", lines: lines(text))
        #expect(result.count == 1)
        #expect(result.first?.rule == "process-singleton")
        #expect(result.first?.line == 2)
    }

    @Test func justifiedSharedIsAccepted() {
        let text = """
        final class Store {
            /// Общий экземпляр процесса: один файл базы на приложение.
            package static let shared = Store()
        }
        """
        #expect(LintRules.processSingletons(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func sharedInCommentOrStringIsNotADeclaration() {
        let text = "// static let shared = X()\nlet note = \"static let shared\""
        #expect(LintRules.singletonDeclarations(lines: lines(text)).isEmpty)
    }

    @Test func singletonBudgetAllowsTenAndRejectsEleven() {
        #expect(LintRules.singletonBudget(total: LintRules.maxProcessSingletons).isEmpty)
        let over = LintRules.singletonBudget(total: LintRules.maxProcessSingletons + 1)
        #expect(over.count == 1)
        #expect(over.first?.rule == "process-singleton-budget")
    }

    // MARK: - architecture imports

    @Test func modelsMayNotImportSwiftUI() {
        let result = LintRules.imports(
            path: "myCoder/Sources/UILayer/Models/A.swift", lines: lines("import SwiftUI"))
        #expect(result.first?.rule == "architecture-models-no-swiftui")
    }

    @Test func viewsMayNotImportSQLite() {
        let result = LintRules.imports(
            path: "myCoder/Sources/UILayer/Views/A.swift", lines: lines("import SQLite"))
        #expect(result.first?.rule == "architecture-views-no-sqlite")
    }

    @Test func coreMayNotImportUIOrSQLite() {
        for banned in ["import SwiftUI", "import AppKit", "import SQLite"] {
            let result = LintRules.imports(
                path: "myCoder/Sources/Core/Models/A.swift", lines: lines(banned))
            #expect(result.map(\.rule) == ["architecture-core-no-ui"], "\(banned)")
        }
        #expect(LintRules.imports(
            path: "myCoder/Sources/Core/Models/A.swift", lines: lines("import Foundation")).isEmpty)
    }

    @Test func uiCyrillicScopeFollowsModuleLayout() {
        for path in ["myCoder/Sources/UILayer/Views/A.swift",
                     "myCoder/Sources/UILayer/App/A.swift",
                     "myCoder/Sources/AppEntry/A.swift"] {
            #expect(LintRules.isUISource(path), "\(path)")
        }
        for path in ["myCoder/Sources/ServicesLayer/A.swift",
                     "myCoder/Sources/UILayer/Services/A.swift",
                     "myCoder/Sources/Core/A.swift",
                     "myCoder/Sources/Views/A.swift"] {
            #expect(!LintRules.isUISource(path), "\(path)")
        }
    }

    @Test func onlyStorageMayImportSQLite() {
        for path in ["myCoder/Sources/ServicesLayer/A.swift",
                     "myCoder/Sources/UILayer/Services/A.swift",
                     "myCoder/Sources/AppEntry/A.swift"] {
            for banned in ["import SQLite", "import SQLite3"] {
                let result = LintRules.imports(path: path, lines: lines(banned))
                #expect(result.map(\.rule) == ["architecture-sqlite-only-storage"], "\(path) \(banned)")
            }
        }
        for banned in ["import SQLite", "import SQLite3"] {
            #expect(LintRules.imports(
                path: "myCoder/Sources/Storage/A.swift", lines: lines(banned)).isEmpty, "\(banned)")
        }
        // Core и Views ловятся своими правилами — без второго нарушения.
        #expect(LintRules.imports(
            path: "myCoder/Sources/Core/A.swift", lines: lines("import SQLite3")).map(\.rule)
            == ["architecture-core-no-ui"])
        #expect(LintRules.imports(
            path: "myCoder/Sources/UILayer/Views/A.swift", lines: lines("import SQLite")).map(\.rule)
            == ["architecture-views-no-sqlite"])
    }

    @Test func servicesMayImportSwiftUI() {
        #expect(LintRules.imports(
            path: "myCoder/Sources/Services/A.swift", lines: lines("import SwiftUI")).isEmpty)
    }

    // MARK: - root hygiene

    @Test func strayRootFileIsReported() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("lint-root-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "x".write(to: root.appendingPathComponent("dns-records.txt"),
                      atomically: true, encoding: .utf8)
        try "x".write(to: root.appendingPathComponent("README.md"),
                      atomically: true, encoding: .utf8)
        let result = LintRules.rootHygiene(root: root)
        #expect(result.map(\.path) == ["dns-records.txt"])
    }

    // MARK: - ratchet

    @Test func newFileViolationFails() {
        let v = LintViolation(rule: "file-max-lines", path: "New.swift", line: 601, message: "too long")
        #expect(LintBaseline.newViolations([v], baseline: [:]) == [v])
    }

    @Test func baselinedViolationIsAllowed() {
        let v = LintViolation(rule: "file-max-lines", path: "Old.swift", line: 601, message: "too long")
        let baseline: LintBaseline.Table = ["file-max-lines": ["Old.swift": 1]]
        #expect(LintBaseline.newViolations([v], baseline: baseline).isEmpty)
    }

    @Test func increasedCountFailsOnlyTheExcess() {
        let a = LintViolation(rule: "function-contract", path: "A.swift", line: 3, message: "func a")
        let b = LintViolation(rule: "function-contract", path: "A.swift", line: 9, message: "func b")
        let baseline: LintBaseline.Table = ["function-contract": ["A.swift": 1]]
        #expect(LintBaseline.newViolations([a, b], baseline: baseline).count == 1)
    }

    @Test("baseline tightens to the current counts and never rises (D6)")
    func baselineTightens() {
        let v = LintViolation(rule: "function-contract", path: "A.swift", line: 1, message: "m")
        let baseline: LintBaseline.Table = [
            "function-contract": ["A.swift": 3, "Gone.swift": 2],
            "file-max-lines": ["A.swift": 1],
        ]
        #expect(LintBaseline.tightened([v], baseline: baseline) == ["function-contract": ["A.swift": 1]])
        #expect(LintBaseline.tightened([v, v], baseline: ["function-contract": ["A.swift": 1]]) == nil)
    }

    @Test func reducedCountPasses() {
        let baseline: LintBaseline.Table = ["function-contract": ["A.swift": 2]]
        #expect(LintBaseline.newViolations([], baseline: baseline).isEmpty)
    }

    @Test func baselineRoundTripKeepsCounts() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lint-baseline-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let v = LintViolation(rule: "file-max-lines", path: "Old.swift", line: 601, message: "too long")
        try LintBaseline.write(violations: [v, v], url: url)
        let table = LintBaseline.load(url: url)
        #expect(table["file-max-lines"]?["Old.swift"] == 2)
        #expect(LintBaseline.newViolations([v], baseline: table).isEmpty)
    }
}
