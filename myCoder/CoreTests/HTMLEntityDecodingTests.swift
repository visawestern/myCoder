import Testing
@testable import MyCoderCore

/// Аудит 2026-12-11, F20: сущности раскрываются ровно один раз, а текст
/// после эмодзи не сдвигается.
@Suite("F20: раскрытие HTML-сущностей в параметрах инструментов")
struct HTMLEntityDecodingTests {

    @Test("`&amp;lt;` даёт `&lt;`, а не `<`")
    func ampersandIsDecodedOnce() {
        #expect(DSMLToolCallParser.decodeHTMLEntities("a &amp;lt; b") == "a &lt; b")
        #expect(DSMLToolCallParser.decodeHTMLEntities("&amp;#65;") == "&#65;")
    }

    @Test("Числовая сущность после эмодзи раскрывается на своём месте")
    func numericEntityAfterEmoji() {
        #expect(DSMLToolCallParser.decodeHTMLEntities("🙂&#65;🙂&#x42;z") == "🙂A🙂Bz")
    }

    @Test("Одинокий `&` остаётся как есть")
    func strayAmpersandIsKept() {
        #expect(DSMLToolCallParser.decodeHTMLEntities("a && b; c & d") == "a && b; c & d")
        #expect(DSMLToolCallParser.decodeHTMLEntities("&unknown;") == "&unknown;")
    }
}
