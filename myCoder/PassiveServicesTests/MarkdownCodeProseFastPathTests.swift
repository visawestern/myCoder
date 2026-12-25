import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Markdown code parser: plain-prose rejoin avoidance parity")
struct MarkdownCodeProseFastPathTests {
    /// Exact previous split/buffer/join path, retained in the test only.
    private func referenceSegments(_ text: String) -> [MarkdownDisplaySegment] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let lines = text.components(separatedBy: "\n")
        var segments: [MarkdownDisplaySegment] = []
        var prose: [String] = []
        var index = 0

        func flushProse() {
            guard !prose.isEmpty else { return }
            let joined = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            prose.removeAll()
            guard !joined.isEmpty else { return }
            segments.append(.prose(joined))
        }

        while index < lines.count {
            let line = lines[index]
            if line.hasPrefix("```") {
                flushProse()
                let language = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                index += 1
                while index < lines.count && !lines[index].hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                let codeText = code.joined(separator: "\n")
                guard !ToolProtocolStripping.isLoneArgObject(codeText) else { continue }
                guard !codeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                segments.append(.code(language: language, code: codeText))
            } else {
                prose.append(line)
                index += 1
            }
        }
        flushProse()
        return segments
    }

    // String Equatable accepts canonically equivalent bytes. Compare every
    // emitted string's actual UTF-8 instead, including language and code.
    private func bytes(_ segments: [MarkdownDisplaySegment]) -> [[[UInt8]]] {
        segments.map { segment in
            switch segment {
            case .prose(let text):
                return [[0], Array(text.utf8)]
            case .code(let language, let code):
                return [[1], Array(language.utf8), Array(code.utf8)]
            }
        }
    }

    @Test("No-fence fast path exactly preserves previous bytes, and fence controls keep the old parser")
    func preciseParity() {
        let unusualFence = String(repeating: "\u{1FEF}", count: 3)
        let fixtures = [
            "", " \t\r\n ", "\u{00A0}\u{2028}", " one line ",
            "NFC café", " \tcafe\u{0301} e\u{0301} 🙂\r\n ",
            "\nold\r\nnew\n\nend\n", "\rbare CR\rinside\r", "line\u{2028}separator",
            "  plain inline `code` with an image ![alt](x.png)  ",
            "text ``` inline\n indented ``` does not open\nend",
            "\n```swift\nlet x = 1\r\n```\noutro",
            "```swift", "before\n```\n\n```\nafter",
            "before\n```\n{\"limit\":30}\n```\nafter",
            "before\n```txt\nunclosed\nline",
            "before\n```txt\n![inside](x.png)\n```\n![outside](y.png)",
            "before\n\(unusualFence)txt\nunicode\n\(unusualFence)\nafter",
            "without fences \u{1FEF}\u{0060} and an emoji 👩‍💻",
            "trailing spaces and no newline\t"
        ]
        // ASCII grave and its canonical Unicode equivalent may be mixed in
        // any of the three fence positions; use the identical old prefix check.
        let marks = ["`", "\u{1FEF}"]
        let mixedFences = marks.flatMap { first in
            marks.flatMap { second in marks.map { first + second + $0 } }
        }
        let mixedFixtures = mixedFences.flatMap { fence in
            ["\(fence)txt",
             "before\r\n\(fence)txt\r\nunicode\r\n```\r\nafter",
             "before\r\n```txt\r\nunicode\r\n\(fence)\r\nafter",
             "  \(fence)txt\nindented, not an opening fence"]
        }
        for fixture in fixtures + mixedFixtures {
            #expect(bytes(MarkdownCodeSegmentLogic.segments(from: fixture)) == bytes(referenceSegments(fixture)),
                    "Byte parity for \(String(reflecting: fixture))")
        }
    }

    @Test("Short and long single-line prose and multiline controls retain historical bytes")
    func representativePlainCorpus() {
        let shortRows = [
            "Что нового?", "  Готово!  ", "просто ответ", "  cafe\u{0301} 🙂 ",
            "ชื่อไฟล์นี้ใช้ได้ไหม", "Show the `identifier` please.", "One sentence with punctuation!",
            "Ещё один короткий запрос", "The result is saved.", "  строка с пробелами  "
        ]
        let longSingleRows = (0..<10).map { row in
            (0..<128).map { line in
                "row \(row) paragraph \(line): cafe\u{0301} — текст! 🙂 inline `identifier` and spaces.   "
            }.joined(separator: " ")
        }
        let multilineRows = (0..<10).map { row in
            (0..<128).map { line in
                "row \(row) paragraph \(line): cafe\u{0301} — текст! 🙂 inline `identifier` and spaces.   "
            }.joined(separator: row.isMultiple(of: 2) ? "\r\n" : "\n")
        }
        for corpus in [shortRows, longSingleRows, multilineRows] {
            #expect(corpus.map { bytes(referenceSegments($0)) }
                        == corpus.map { bytes(MarkdownCodeSegmentLogic.segments(from: $0)) })
        }
        guard ProcessInfo.processInfo.environment["MYCODER_QA_MARKDOWN_PROSE_TIMING"] == "1" else { return }
        compareTimings(label: "short dialogue 10×100", corpus: (0..<100).flatMap { _ in shortRows })
        compareTimings(label: "long single-line 10×128 paragraphs", corpus: longSingleRows)
        compareTimings(label: "multiline control 10×128 lines", corpus: multilineRows)
    }

    private func compareTimings(label: String, corpus: [String]) {
        var referenceTimes: [Duration] = []
        var candidateTimes: [Duration] = []
        func measured(_ parse: (String) -> [MarkdownDisplaySegment]) -> (Duration, [[MarkdownDisplaySegment]]) {
            let start = ContinuousClock.now
            let parsed = corpus.map(parse)
            return (start.duration(to: ContinuousClock.now), parsed)
        }
        for pass in 0..<7 {
            let before: (Duration, [[MarkdownDisplaySegment]])
            let after: (Duration, [[MarkdownDisplaySegment]])
            if pass.isMultiple(of: 2) {
                before = measured(referenceSegments)
                after = measured(MarkdownCodeSegmentLogic.segments)
            } else {
                after = measured(MarkdownCodeSegmentLogic.segments)
                before = measured(referenceSegments)
            }
            referenceTimes.append(before.0)
            candidateTimes.append(after.0)
            #expect(before.1.map(bytes) == after.1.map(bytes))
        }
        // Informational paired CPU measurements only, no flaky time assertion.
        print("Plain prose parser \(label), 7 paired samples: old=\(referenceTimes.sorted()[3]), new=\(candidateTimes.sorted()[3])")
    }
}
