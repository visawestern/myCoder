import Foundation
import Testing
@testable import MyCoderLint

/// Правила против утрамбовки (книга, п. 3.5): каждое ловит нарушение и
/// принимает обычный код.
@Suite("myCoder lint — density rules")
struct MyCoderLintDensityTests {

    private func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
    }

    // MARK: - one-statement-per-line

    @Test func severalStatementsOnOneLineAreReported() {
        let text = "func f() {\n    a = 1; b = 2\n    if x { y = true; break }\n}"
        let result = LintRules.statementsPerLine(path: "A.swift", lines: lines(text))
        #expect(result.map(\.line) == [2, 3])
        #expect(result.first?.rule == "one-statement-per-line")
    }

    @Test func semicolonInStringsAndCommentsIsIgnored() {
        let text = """
        let joined = items.joined(separator: "; ")
        let nested = "\\(list.joined(separator: "; ")) done"
        let raw = #"[^;"]*"#
        let escaped = "\\"; still a string"
        call() // a; b
        """
        #expect(LintRules.statementsPerLine(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func semicolonAfterInterpolationIsReported() {
        #expect(LintRules.hasStatementSeparator(#"let a = "\(b)"; let c = 1"#))
        #expect(LintRules.hasStatementSeparator(#"let a = "x\(f("y"))z""#) == false)
    }

    // MARK: - file-soft-lines

    @Test func softFileLimitWarnsBetween451And600() {
        #expect(LintRules.softFileLength(
            path: "A.swift", lines: Array(repeating: "// x", count: 450)).isEmpty)
        let warned = LintRules.softFileLength(path: "A.swift", lines: Array(repeating: "// x", count: 451))
        #expect(warned.first?.rule == "file-soft-lines")
        // Больше 600 — уже ошибка `file-max-lines`, предупреждение не дублируется.
        #expect(LintRules.softFileLength(
            path: "A.swift", lines: Array(repeating: "// x", count: 601)).isEmpty)
        #expect(LintRules.warningRules.contains("file-soft-lines"))
    }

    // MARK: - function-max-lines

    @Test func longFunctionIsWarned() {
        let body = Array(repeating: "    step()", count: 60)
        let text = (["func long() {"] + body + ["}"]).joined(separator: "\n")
        let result = LintRules.functionLength(path: "A.swift", lines: lines(text))
        #expect(result.count == 1)
        #expect(result.first?.rule == "function-max-lines")
        #expect(LintRules.warningRules.contains("function-max-lines"))
    }

    @Test func shortFunctionAndProtocolRequirementAreAccepted() {
        let body = Array(repeating: "    step()", count: 58)
        let text = (["protocol P {", "    func need()", "}", "func short() {"] + body + ["}"])
            .joined(separator: "\n")
        #expect(LintRules.functionLength(path: "A.swift", lines: lines(text)).isEmpty)
    }
}
