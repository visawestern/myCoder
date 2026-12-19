import Foundation
import Testing
@testable import MyCoderCore

/// Значение JSON без потерь (книга, п. 3.3): граница между байтами и моделями.
///
/// Входы: тексты JSON и литералы. Выходы: значения, байты и доступ к полям.
@Suite("JSONValue — граница JSON ↔ модель")
struct JSONValueTests {

    @Test("Логическое не становится числом, число не становится логическим")
    func boolVersusNumber() throws {
        let value = try JSONValue.decode(Data(#"{"a":true,"b":1,"c":0,"d":false}"#.utf8))
        #expect(value["a"] == .bool(true))
        #expect(value["b"] == .number(1))
        #expect(value["c"] == .number(0))
        #expect(value["d"] == .bool(false))
    }

    @Test("Целое пишется без дробной части, дробное — как есть")
    func integerEncoding() throws {
        let data = try JSONValue.object(["max_tokens": .number(1024), "temperature": .number(0.5)]).encoded()
        #expect(String(decoding: data, as: UTF8.self) == #"{"max_tokens":1024,"temperature":0.5}"#)
    }

    @Test("Вложенные массивы, null и юникод переживают JSON → значение → JSON")
    func roundTrip() throws {
        let text = #"{"list":[1,"два",null,{"x":[true]}],"empty":{},"none":null}"#
        let value = try JSONValue.decode(Data(text.utf8))
        #expect(try JSONValue.decode(value.encoded()) == value)
        #expect(value["list"]?.arrayValue?.count == 4)
        #expect(value["none"] == .null)
        #expect(value["missing"] == nil)
    }

    @Test("Числа строками читаются как числа там, где их ждут")
    func numericStrings() {
        #expect(JSONValue.string("42").intValue == 42)
        #expect(JSONValue.number(7.9).intValue == 7)
        #expect(JSONValue.string("abc").intValue == nil)
        #expect(JSONValue.string("0.25").doubleValue == 0.25)
        #expect(JSONValue.bool(true).intValue == nil)
    }

    @Test("Аргумент инструмента строкой: число, логическое, объект и null")
    func argumentText() {
        #expect(JSONValue.number(20).argumentText == "20")
        #expect(JSONValue.number(1.5).argumentText == "1.5")
        #expect(JSONValue.bool(true).argumentText == "true")
        #expect((["b": 1, "a": "x"] as JSONValue).argumentText == #"{"a":"x","b":1}"#)
        #expect(JSONValue.null.argumentText == nil)
    }

    @Test("Незнакомые поля отбираются отдельно")
    func unknownFields() {
        let object: [String: JSONValue] = ["model": "m", "system_fingerprint": "fp", "extra": [1]]
        #expect(JSONValue.unknownFields(of: object, known: ["model"])
                == ["system_fingerprint": "fp", "extra": [1]])
    }

    @Test("Битый JSON — ошибка, а не пустое значение")
    func invalidJSON() {
        #expect(throws: (any Error).self) { try JSONValue.decode(Data("{not json".utf8)) }
    }
}
