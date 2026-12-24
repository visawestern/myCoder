import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Превью в шапке закрытого спойлера (owner report 2026-12-06): первая
/// непустая строка содержимого — только из уже загруженного в памяти
/// текста, без запуска ленивой загрузки.
@Suite("SpoilerHeaderPreview — превью шапки закрытого спойлера")
struct SpoilerHeaderPreviewLogicTests {

    @Test("firstLine: пустой и пробельный текст → nil")
    func firstLineEmpty() {
        #expect(SpoilerHeaderPreviewLogic.firstLine(of: "") == nil)
        #expect(SpoilerHeaderPreviewLogic.firstLine(of: "   \n\n \t ") == nil)
    }

    @Test("firstLine: пропускает пустые строки, схлопывает пробелы")
    func firstLineSkipsBlanksAndCollapsesWhitespace() {
        #expect(SpoilerHeaderPreviewLogic.firstLine(of: "\n\n  Let  me\tcontinue   research  \nвторая строка")
                == "Let me continue research")
    }

    @Test("firstLine: одна строка без переносов возвращается как есть (trim)")
    func firstLineSingleLine() {
        #expect(SpoilerHeaderPreviewLogic.firstLine(of: "  Fetching data  ") == "Fetching data")
    }

    @Test("Prefix scanning preserves the old Character and whitespace semantics",
          arguments: ["", "\n", "\n \t\n", "  one  two \nignored", "first\r\nsecond",
                      "\r\nfirst\nignored", "\u{2028} one\u{00A0}two\nrest",
                      "  👩🏽‍💻  e\u{301}\nignored", "\n\t\nlast", "last\n"])
    func prefixMatchesLegacy(text: String) {
        let previous = legacyFirstLine(text)
        #expect(SpoilerHeaderPreviewLogic.firstLine(of: text) == previous)
        #expect(SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: false, text: text)
            == SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: false, preview: previous))
        #expect(SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: true, text: text) == "")
    }

    @Test("Report old/new header formatting on the same 100,000-line hidden tail")
    func longHiddenTail() {
        // Construct the input before timing. Neither path reads files or
        // touches application state, settings or the WindowServer.
        let text = "\n\t  visible  synthetic header \n" + String(repeating: "let payload = 123\n", count: 100_000)
        let clock = ContinuousClock()
        for sample in 0..<4 {
            // Balance the ordering. Both variants format the very same input
            // once closed and once open; only formatting is timed.
            for old in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
                let start = clock.now
                let closed: String
                let open: String
                if old {
                    closed = SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: false, preview: legacyFirstLine(text))
                    open = SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: true, preview: legacyFirstLine(text))
                } else {
                    closed = SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: false, text: text)
                    open = SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: true, text: text)
                }
                let elapsed = start.duration(to: clock.now)
                #expect(closed == " — visible synthetic header")
                #expect(open.isEmpty)
                print("P01_HEADER_FORMAT sample=\(sample + 1) variant=\(old ? "before" : "after") duration=\(elapsed)")
            }
        }
    }

    // Exact previous production implementation, retained as a test-only
    // compatibility oracle and the before side of the diagnostic comparison.
    private func legacyFirstLine(_ text: String) -> String? {
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let collapsed = rawLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !collapsed.isEmpty { return collapsed }
        }
        return nil
    }

    @Test("headerSuffix: закрыт и есть превью → « — превью»")
    func suffixWhenCollapsed() {
        #expect(SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: false, preview: "первая строка")
                == " — первая строка")
    }

    @Test("headerSuffix: открыт → пусто, превью не показывается")
    func suffixWhenExpanded() {
        #expect(SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: true, preview: "первая строка") == "")
    }

    @Test("headerSuffix: нет превью → пусто, без висячего тире")
    func suffixWithoutPreview() {
        #expect(SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: false, preview: nil) == "")
        #expect(SpoilerHeaderPreviewLogic.headerSuffix(isExpanded: false, preview: "  ") == "")
    }
}
