import Testing
@testable import myCoder

/// Умные слэши: декодируются только настоящие переносы (`\n`, `\r`, `\\`),
/// нераспознанные последовательности остаются печатными — пути не ломаются.
@Suite("SmartEscapeLogic — умная обработка слэшей")
struct SmartEscapeLogicTests {

    @Test("литеральные \\n и \\r\\n становятся переводами строк")
    func newlinesDecoded() {
        #expect(SmartEscapeLogic.decodeEscapes(in: "one\\ntwo") == "one\ntwo")
        #expect(SmartEscapeLogic.decodeEscapes(in: "one\\r\\ntwo") == "one\ntwo")
        // Голый \r не в паре — не перенос: остаётся как напечатано (пути).
        #expect(SmartEscapeLogic.decodeEscapes(in: "one\\rtwo") == "one\\rtwo")
    }

    @Test("пути с обратными слэшами остаются как напечатаны")
    func pathsStayPrintable() {
        let path = "tests\\test\\standalone\\reports.py"
        #expect(SmartEscapeLogic.decodeEscapes(in: path) == path)
        #expect(SmartEscapeLogic.decodeOutsideFences(path) == path)
    }

    @Test("двойной слэш схлопывается, следующий символ не декодируется")
    func escapedBackslash() {
        // Вход (4 символа после a: \ \ n b) — литеральный \n в тексте.
        #expect(SmartEscapeLogic.decodeEscapes(in: "a\\\\nb") == "a\\nb")
    }

    @Test("внутри fence-блока escape не трогаются")
    func fencesUntouched() {
        let text = "before\\nafter\n```python\nx = \"a\\nb\"\n```\nout\\nend"
        let decoded = SmartEscapeLogic.decodeOutsideFences(text)
        #expect(decoded.contains("before\nafter"))
        #expect(decoded.contains("x = \"a\\nb\""))
        #expect(decoded.contains("out\nend"))
    }

    @Test("\\u-последовательности умный декодер не трогает")
    func unicodeEscapesUntouched() {
        #expect(SmartEscapeLogic.decodeEscapes(in: "\\U0410\\u0041") == "\\U0410\\u0041")
    }
}
