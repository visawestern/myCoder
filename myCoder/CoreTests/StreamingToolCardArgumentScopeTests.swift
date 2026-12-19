import Foundation
import Testing
@testable import MyCoderCore

@Suite("Живая карточка читает аргументы только реального вызова")
struct StreamingToolCardArgumentScopeTests {
    private let began = Date(timeIntervalSince1970: 100)
    private let argumentPrefix = #"{"path":"aquarium.html","content":""#
    private let suffix = #"","metadata":{"name":"read_file","path":"annotation.txt","content":"x"},"list":[{"path":"array.txt","content":"??"}]}"#

    @Test("Нативный вызов не видит одноимённые аргументы в объектах и массивах")
    func nativeNestedMetadata() throws {
        let body = "Строка\n" + String(repeating: "A", count: 140 * 1024)
        let wireBody = String(decoding: try JSONEncoder().encode(body).dropFirst().dropLast(), as: UTF8.self)
        var progress = StreamingToolProgress()
        let head = NativeToolCall(id: "a", name: "write_file", arguments: argumentPrefix + wireBody)
        let full = NativeToolCall(id: "a", name: "write_file", arguments: head.arguments + suffix)
        _ = progress.update(text: "", calls: [head], now: began)
        let first = try #require(progress.cards.first)
        let logs = progress.update(text: "", calls: [full], cut: true, now: began.addingTimeInterval(9))
        let card = try #require(progress.cards.first)
        #expect(first.bytes == body.utf8.count)
        #expect(card.target == full.emulatedArguments()["path"])
        #expect(card.target == "aquarium.html")
        #expect(card.bytes == first.bytes)
        #expect(card.preview == first.preview)
        #expect(card.elapsed == 9)
        #expect(card.truncatedByLimit)
        #expect(logs.count == 1)
        #expect(logs.first?.contains("cut by the output limit") == true)
    }

    @Test("Текстовые формы используют только выбранный объект аргументов",
          arguments: ["args", "arguments", "parameters", "string", "function", "shorthand"])
    func textArgumentScopes(shape: String) throws {
        let inner = argumentPrefix + #"строка\n\"quoted\" 😀"# + suffix
        let before = #"{"metadata":{"name":"read_file","path":"wrong.txt","content":"wrong"},"name":"write_file","#
        let after = #","context":{"name":"read_file","path":"ending.txt","content":"?"}}"#
        let encoded = String(decoding: try JSONEncoder().encode(inner), as: UTF8.self)
        let text: String
        switch shape {
        case "string": text = before + #""arguments":"# + encoded + after
        case "function": text = #"{"type":"function","function":"# + before + #""arguments":"# + encoded + after + "}"
        case "shorthand": text = "write_file " + inner
        default: text = before + "\"" + shape + "\":" + inner + after
        }
        var progress = StreamingToolProgress()
        let opening = "```tool\n" + text
        _ = progress.update(text: opening, now: began)
        let card = try #require(progress.cards.first)
        #expect(card.toolName == "write_file")
        #expect(card.target == "aquarium.html")
        #expect(card.bytes == "строка\n\"quoted\" 😀".utf8.count)
        #expect(card.preview == "строка\n\"quoted\" 😀")
        _ = progress.update(text: opening + "\n```", now: began.addingTimeInterval(2))
        #expect(progress.cards.isEmpty)
    }

    @Test("Типизированные аргументы не берутся из вложенных одиночных объектов")
    func noBackfillFromNestedValues() throws {
        let card = try #require(StreamingToolCallCardLogic.card(name: "write_file",
            arguments: #"{"metadata":{"path":"not-a-target.txt","content":"not the body"}}"#,
            startedAt: began, now: began, truncatedByLimit: false))
        #expect(card.target == nil)
        #expect(card.bytes == 0)
        #expect(card.preview.isEmpty)
    }

    @Test("При выборе оболочки отображение совпадает с порядком исполнителя")
    func argumentKeyPrecedence() throws {
        let object = #"{"name":"write_file","parameters":{"path":"c.txt","content":"ccc"},"arguments":{"path":"b.txt","content":"bb"},"args":{"path":"a.txt","content":"a"}}"#
        let card = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n" + object, startedAt: began, now: began))
        let actual = try #require(WebToolProtocolEmulator.decodeSingleCall(object))
        #expect(card.target == actual.arguments["path"])
        #expect(card.bytes == actual.arguments["content"]?.utf8.count)
        #expect(card.bytes == 1)
    }
}
