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
