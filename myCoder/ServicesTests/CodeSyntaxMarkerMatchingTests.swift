import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Code syntax marker boundaries")
struct CodeSyntaxMarkerMatchingTests {
    private func check(_ code: String, language: String, expected: [(String, CodeTokenKind)]) {
        let tokens = CodeSyntaxHighlighter.tokenize(code, language: language)
        #expect(tokens == expected.map { CodeToken(text: $0.0, kind: $0.1) })
        #expect(tokens.map(\.text).joined() == code)
        let rendered = CodeSyntaxHighlighter.attributed(
            code, language: language, palette: CodeTheme.githubDark.palette
        )
        #expect(String(rendered.characters) == code)
    }

    @Test("Line, block and HTML comment markers retain their exact precedence and boundaries")
    func commentMarkers() {
        check("x // note🙂\n/* a* / b */ y\n\"/*opaque*/\" /", language: "swift", expected: [
            ("x ", .text), ("// note🙂", .comment), ("\n", .text), ("/* a* / b */", .comment),
            (" y\n", .text), ("\"/*opaque*/\"", .string), (" /", .text)
        ])
        check("SELECT 1 -- note\n/*x*/ z -", language: "sql", expected: [
            ("SELECT", .keyword), (" ", .text), ("1", .number), (" ", .text),
            ("-- note", .comment), ("\n", .text), ("/*x*/", .comment), (" z -", .text)
        ])
        check("<!-- first🙂 --><p><!-- open", language: "html", expected: [
            ("<!-- first🙂 -->", .comment), ("<p>", .text), ("<!-- open", .comment)
        ])
        check("/* closing? *", language: "swift", expected: [("/* closing? *", .comment)])
    }

    @Test("Incomplete prefixes and compound Unicode characters do not become comment markers")
    func falseMarkers() {
        let text = "/\u{0301}/ x /"
        check(text, language: "swift", expected: [(text, .text)])
        check("<!-", language: "html", expected: [("<!-", .text)])
        check("/", language: "swift", expected: [("/", .text)])
    }

    @Test("A raw triple-quoted string retains line markers as literal text")
    func tripleQuoteMarkers() {
        let literal = "r\"\"\"# not comment\nline\"\"\""
        check(literal + " # note\n#", language: "python", expected: [
            (literal, .string), (" ", .text), ("# note", .comment), ("\n", .text), ("#", .comment)
        ])
        check("\"\"", language: "python", expected: [("\"\"", .string)])
    }
}

/// One matched cold-lexer timing workload. Run the same test file against
/// the old and new production lexer; the exact token oracle is independent
/// of either version. This measures lexing only, not complete chat latency.
@MainActor
@Suite("Cold code syntax marker timing", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_SYNTAX_MARKER_MEASURE"] == "1"))
struct CodeSyntaxMarkerTimingTests {
    @Test("Repeated typical statements and long block comments preserve all tokens")
    func coldLexerTiming() throws {
        let statement = "let value = 1 // fixture🙂\n"
        let statementTokens = [
            CodeToken(text: "let", kind: .keyword), CodeToken(text: " value = ", kind: .text),
            CodeToken(text: "1", kind: .number), CodeToken(text: " ", kind: .text),
            CodeToken(text: "// fixture🙂", kind: .comment), CodeToken(text: "\n", kind: .text)
        ]
        let block = "/* " + String(repeating: "body * / α🙂 ", count: 8) + " */"
        let blockTokens = [CodeToken(text: block, kind: .comment), CodeToken(text: "\n", kind: .text)]

        try measure(name: "statements", unit: statement, unitTokens: statementTokens, count: 1_200)
        try measure(name: "comments", unit: block + "\n", unitTokens: blockTokens, count: 600)
    }

    private func measure(name: String, unit: String, unitTokens: [CodeToken], count: Int) throws {
        let source = String(repeating: unit, count: count)
        let expected = Array(repeating: unitTokens, count: count).flatMap { $0 }
        try #require(expected.map(\.text).joined() == source)
        // Untimed preflight; every recorded call still performs a full token
        // pass instead of looking up the attributed-string cache.
        try #require(CodeSyntaxHighlighter.tokenize(source, language: "swift") == expected)
        for iteration in 1...5 {
            let start = DispatchTime.now().uptimeNanoseconds
            let actual = CodeSyntaxHighlighter.tokenize(source, language: "swift")
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            try #require(actual == expected)
            print("CODE_LEXER_MARKERS \(name) pass=\(iteration) bytes=\(source.utf8.count) tokens=\(actual.count) ms=\(elapsed)")
        }
    }
}
