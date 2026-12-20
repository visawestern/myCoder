import Foundation
import Testing
@testable import MyCoderLint

/// Правило `try-question-unexplained` (книга, п. 5.1): ловит голый `try?`
/// и принимает пояснённый, а также `try?` в строках и комментариях.
@Suite("myCoder lint — explained try?")
struct MyCoderLintErrorsTests {

    private func lines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
    }

    @Test func bareTryQuestionIsReportedPerOccurrence() {
        let text = "let a = try? load()\nlet b = (try? one(), try? two())"
        let result = LintRules.unexplainedTryQuestion(path: "A.swift", lines: lines(text))
        #expect(result.map(\.line) == [1, 2, 2])
        #expect(result.first?.rule == "try-question-unexplained")
        #expect(LintRules.warningRules.contains("try-question-unexplained"))
    }

    @Test func explainedTryQuestionIsAccepted() {
        let text = "let a = try? load() // best-effort: optional cache, rebuilt on miss"
        #expect(LintRules.unexplainedTryQuestion(path: "A.swift", lines: lines(text)).isEmpty)
    }

    @Test func tryQuestionInStringsAndCommentsIsIgnored() {
        let text = """
        let hint = "replace try? with do/catch"
        // try? here is only prose
        """
        #expect(LintRules.unexplainedTryQuestion(path: "A.swift", lines: lines(text)).isEmpty)
    }
}
