import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// C4 (жалоба владельца 2026-11-09, скриншот): «зачем двойной набор номера
/// строки?».
///
/// `ContextMaterializer` рендерит код как `42 | let x = …` — это РЕАЛЬНЫЕ
/// номера строк файла, нужные для цитат. `CodeBlockSpoilerView` сверху рисует
/// ещё и свой gutter `1, 2, 3…`, поэтому в чате появлялись два столбца
/// номеров. Чистая логика ниже решает, нужен ли gutter: если номера уже
/// встроены и последовательны — второй столбец не рисуется.
@MainActor
@Suite("Номера строк в кодовых блоках (C4)")
struct CodeLineNumberingLogicTests {

    @Test("Встроенные последовательные номера распознаются")
    func detectsEmbeddedSequentialNumbers() {
        let code = """
        42 | let first = 1
        43 | let second = 2
        44 | let third = 3
        """
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: code) == [42, 43, 44])
    }

    @Test("Пустые строки не ломают распознавание")
    func blankLinesDoNotBreakDetection() {
        let code = """
        7 | func f() {

        8 | }
        """
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: code) == [7, 8])
    }

    @Test("Обычный код без номеров не считается нумерованным")
    func plainCodeIsNotNumbered() {
        let code = """
        let first = 1
        let second = 2
        """
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: code) == nil)
    }

    @Test("Не-последовательные номера не считаются встроенной нумерацией")
    func nonSequentialNumbersAreNotNumbering() {
        let code = """
        10 | let first = 1
        20 | let second = 2
        """
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: code) == nil)
    }

    @Test("Смешанный блок (часть строк без номеров) не нумерованный")
    func mixedBlockIsNotNumbered() {
        let code = """
        1 | let first = 1
        let second = 2
        """
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: code) == nil)
    }

    @Test("Одна строка с номером — ещё не нумерованный блок")
    func singleLineIsNotEnough() {
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: "1 | let x = 1") == nil)
    }

    @Test("Gutter рисуется только для ненумерованного кода и включённой настройки")
    func gutterDecision() {
        let numbered = "5 | a\n6 | b"
        let plain = "a\nb"
        #expect(!CodeLineNumberingLogic.shouldShowGutter(code: numbered, showLineNumbers: true))
        #expect(CodeLineNumberingLogic.shouldShowGutter(code: plain, showLineNumbers: true))
        #expect(!CodeLineNumberingLogic.shouldShowGutter(code: plain, showLineNumbers: false))
    }

    @Test("Diff-блок не принимается за нумерацию")
    func diffIsNotNumbering() {
        let code = """
        + added line
        - removed line
        """
        #expect(CodeLineNumberingLogic.embeddedLineNumbers(in: code) == nil)
    }
}

@Suite("Logical code line count without materializing hidden lines")
struct CodeLogicalLineCountTests {
    @Test("Native Foundation LF separator semantics are preserved by both counting paths",
          arguments: [
              "", "\n", "\n\n", "\nregular\n", "left\nright",
              "\r\n", "left\r\nright\r\n", "left\rright", "\r",
              "a\u{0085}b\u{2028}c\u{2029}d", "a\u{0000}b\n",
              "👩🏽‍💻\n e\u{301}", "a\n\u{301}\nb",
              "\r\n\n\r\n", "一二三\r\nไทย\nالعربية", "long without delimiter"
          ])
    func preservesFoundationCount(code: String) {
        let expected = max(1, code.components(separatedBy: "\n").count)
        #expect(CodeLineNumberingLogic.logicalLineCount(in: code) == expected)
        // Exercise the iterator fallback even on hosts whose String is contiguous.
        #expect(CodeLineNumberingLogic.logicalLineCountInSequence(AnySequence(code.utf8)) == expected)
    }

    @Test("LF Unicode scalar counts CRLF once, preserves blank lines, ignores other separators")
    func exactKnownCounts() {
        #expect(CodeLineNumberingLogic.logicalLineCount(in: "") == 1)
        #expect(CodeLineNumberingLogic.logicalLineCount(in: "\n\n") == 3)
        #expect(CodeLineNumberingLogic.logicalLineCount(in: "a\r\nb\r\n") == 3)
        #expect(CodeLineNumberingLogic.logicalLineCount(in: "\r\u{0085}\u{2028}\u{2029}") == 1)
        #expect(CodeLineNumberingLogic.logicalLineCount(in: "🤍\n\u{0000}e\u{301}\n") == 3)
    }

    @Test("Report the previous materializing count versus the current count on prebuilt text")
    func comparativeCount() {
        let inputs = [
            ("short", "let a = 1\nlet b = 2"),
            ("1k", String(repeating: "let payload = 1\n", count: 1_000)),
            ("100k", String(repeating: "let payload = 1\n", count: 100_000)),
            ("mixed", String(repeating: "🙂 λ e\u{301}\r\nไทย\n\r", count: 20_000)),
            ("noLF", String(repeating: "let payload = 1 ", count: 100_000))
        ]
        let clock = ContinuousClock()
        for (shape, code) in inputs {
            let expected = max(1, code.components(separatedBy: "\n").count)
            for sample in 0..<4 {
                for before in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let start = clock.now
                    let count = before
                        ? max(1, code.components(separatedBy: "\n").count)
                        : CodeLineNumberingLogic.logicalLineCount(in: code)
                    let elapsed = start.duration(to: clock.now)
                    #expect(count == expected)
                    print("P01_LINE_COUNT shape=\(shape) sample=\(sample + 1) "
                          + "variant=\(before ? "before" : "after") duration=\(elapsed) lines=\(count)")
                }
            }
        }
    }
}
