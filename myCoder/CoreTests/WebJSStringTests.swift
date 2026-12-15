import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `WebJSString.encode`: экранирование строки в JS-литерал —
/// кавычки, бэкслэши, переводы строк, управляющие символы, unicode, пусто.
/// Контракт: результат можно вставить в JS как `"..."`.
@Suite("WebJSString — кодирование в JS-литерал")
struct WebJSStringTests {

    @Test("encode: результат — литерал с кавычками (контракт docstring)")
    func quotedLiteral() {
        // ["..."] → "..." — внешние КАВЫЧКИ остаются: готовый JS-литерал.
        #expect(WebJSString.encode("") == #""""#)
        #expect(WebJSString.encode("hello world") == #""hello world""#)
    }

    @Test("encode: кавычки и бэкслэши экранированы внутри литерала")
    func escapes() {
        // Явные unicode-константы: один бэкслэш и одна кавычка.
        let bs = "\u{5C}"
        let q = "\u{22}"

        // Кавычки внутри строки → \" внутри литерала.
        #expect(WebJSString.encode("say \(q)hi\(q)") == "\(q)say \(bs)\(q)hi\(bs)\(q)\(q)")
        // Один бэкслэш → два (JSON-экранирование).
        #expect(WebJSString.encode("back\(bs)slash") == "\(q)back\(bs)\(bs)slash\(q)")
        // Escape-последовательности остаются байт-в-байт.
        #expect(WebJSString.encode("tab\there") == "\(q)tab\(bs)there\(q)")
        #expect(WebJSString.encode("nl\nhere") == "\(q)nl\(bs)nhere\(q)")
    }

    @Test("encode: управляющие символы и unicode")
    func controlAndUnicode() {
        let encoded = WebJSString.encode("bell\u{7}end")
        #expect(encoded.contains("\\u0007"))
        #expect(encoded.hasSuffix(#"end""#))
        // Юникод остаётся как есть (UTF-8 литерал).
        #expect(WebJSString.encode("日本語") == #""日本語""#)
    }

    @Test("encode: roundtrip — декодирование возвращает исходную строку")
    func roundTrip() throws {
        for original in ["", "plain", #"quote"and\slash"#, "line\nbreak", "日本語テキスト"] {
            let encoded = WebJSString.encode(original)
            let wrapped = Data("[\(encoded)]".utf8)
            let back = try JSONSerialization.jsonObject(with: wrapped) as? [String]
            #expect(back?.first == original, "\(original) → \(encoded)")
        }
    }
}