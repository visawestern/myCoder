import Foundation
import MyCoderCore
import MyCoderUI
import Testing

@MainActor
@Suite("Маскирование сырого ответа Direct")
struct RawResponseRedactionTests {
    private func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(
            withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]
        ), as: UTF8.self)
    }

    private func object(_ value: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
    }

    @Test("SSE и вложенная строка JSON не показывают синтетический секрет")
    func masksNestedSSE() throws {
        let fake = "SYNTHETIC-81/\"\\\n例-raw-fixture"
        let ordinary = "Обычная диагностика: 雪 / \\ \" без изменений."
        SecretRedactor.register(fake)
        let mask = SecretRedactor.mask(fake)
        let inner = "{ \"sample\": \(try json(fake)), \"ordinary\":\(try json(ordinary)), \"number\": 1.2300 }"
        let prefix = " \tdata:\t"
        let outer = "{ \"z-upstream\": \(try json(inner)), \"a-ordinary\": \(try json(ordinary)) }\n"
        let raw = ["data: [DONE]", fake, prefix + outer, inner, ordinary]
        let events = RawResponseSpoilerView(rawEvents: raw).rawEvents

        #expect(events.count == raw.count)
        #expect(events[0] == raw[0])
        #expect(events[1] == mask)
        #expect(events[2].hasPrefix(prefix + "{ \"z-upstream\": "))
        #expect(events[2].hasSuffix(", \"a-ordinary\": \(try json(ordinary)) }\n"))
        let decoded = try object(String(events[2].dropFirst(prefix.count)))
        let nested = try #require(decoded["z-upstream"] as? String)
        #expect(nested == inner.replacingOccurrences(of: try json(fake), with: try json(mask)))
        #expect(try object(nested)["sample"] as? String == mask)
        #expect(decoded["a-ordinary"] as? String == ordinary)
        #expect(try object(events[3])["sample"] as? String == mask)
        #expect(events[4] == ordinary)
    }

    @Test("Экранированный Unicode маскируется даже в JSON внутри массива")
    func masksEscapedUnicodeThroughArray() throws {
        let fake = "SYNTHETIC-81-雪-array-fixture"
        SecretRedactor.register(fake)
        let inner = #"{"sample":"SYNTHETIC-81-\u96ea-array-fixture","label":"見本"}"#
        let array = try json([inner])
        let outer = try json(["upstream": array])
        let raw = RawResponseSpoilerView(rawEvents: [outer]).rawEvents[0]
        let encodedArray = try #require(try object(raw)["upstream"] as? String)
        let rows = try #require(JSONSerialization.jsonObject(with: Data(encodedArray.utf8)) as? [String])
        let decoded = try object(try #require(rows.first))
        #expect(decoded["sample"] as? String == SecretRedactor.mask(fake))
        #expect(decoded["label"] as? String == "見本")
    }

    @Test("Подсказки по имени поля и пустые кадры остаются рабочими")
    func preservesPlainAndContextualMasks() throws {
        let raw = #"{"api_key":"fixtureN0tAKey1234","ordinary":"без перемен"}"#
        let events = RawResponseSpoilerView(rawEvents: ["", raw, "ordinary: [DONE]"]).rawEvents
        let decoded = try object(events[1])
        #expect(decoded["api_key"] as? String == "…[masked]")
        #expect(decoded["ordinary"] as? String == "без перемен")
        #expect(events[0].isEmpty)
        #expect(events[2] == "ordinary: [DONE]")
    }

    @Test("Экранированные имя и значение секретного поля в строке JSON")
    func escapedFieldName() throws {
        let inner = #"{"api\u005fkey" : "fixtureN0tAKey1234", "access_token":"abc\u0031/+secret","label":"keep"}"#
        let outer = try json(["nested": inner])
        let event = RawResponseSpoilerView(rawEvents: [outer]).rawEvents[0]
        let nested = try #require(try object(event)["nested"] as? String)
        let decoded = try object(nested)
        #expect(decoded["api_key"] as? String == "…[masked]")
        #expect(decoded["access_token"] as? String == "…[masked]")
        #expect(decoded["label"] as? String == "keep")
    }

    @Test("Значение чувствительного ключа скрывается целиком, включая объекты и массивы")
    func masksCompositeValues() throws {
        let raw = #"{"pass\u0077ord":["p@ss",{"nested":"bracket ] ,"}],"token":{"value":"ab+/xy"},"label":"keep","apiKey":42}"#
        let event = RawResponseSpoilerView(rawEvents: [raw]).rawEvents[0]
        let result = try object(event)
        for key in ["password", "token", "apiKey"] {
            #expect(result[key] as? String == "…[masked]")
        }
        #expect(result["label"] as? String == "keep")
        #expect(!event.contains("p@ss"))
        #expect(!event.contains("ab+/xy"))
    }

    @Test("Слишком глубокий или большой JSON скрывается, соседние строки остаются")
    func payloadLimitsFailClosed() throws {
        let fake = "SYNTHETIC-81-limit-fixture-雪"
        SecretRedactor.register(fake)
        var nested = try json(["sample": fake])
        for _ in 0..<10 { nested = try json(["upstream": nested]) }
        let frame = try json(["neighbor": "сосед", "upstream": nested])
        let huge = try json(["data": String(repeating: "x", count: 512 * 1024) + fake])
        let events = RawResponseSpoilerView(rawEvents: [frame, "data: " + huge, "отдельный кадр"]).rawEvents

        var decoded: Any = try object(events[0])
        #expect((decoded as? [String: Any])?["neighbor"] as? String == "сосед")
        while let dictionary = decoded as? [String: Any],
              let upstream = dictionary["upstream"] as? String {
            decoded = try JSONSerialization.jsonObject(with: Data(upstream.utf8), options: [.fragmentsAllowed])
        }
        #expect(decoded as? String == "…[masked]")
        let hugeIsMasked = events[1] == #"data: "…[masked]""#
        #expect(hugeIsMasked)
        #expect(events[2] == "отдельный кадр")
    }
}
