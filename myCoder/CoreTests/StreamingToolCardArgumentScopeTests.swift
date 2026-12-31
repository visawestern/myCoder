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

    @Test("Text and native cards count only the selected directory arguments",
          arguments: ["args", "arguments", "parameters", "string", "function", "shorthand"])
    func ordinaryToolByteParity(shape: String) throws {
        let selected = #"{"path":"docs/пример","nested":{"label":"same fixture"}}"#
        let encoded = String(decoding: try JSONEncoder().encode(selected), as: UTF8.self)
        let name = "list_dir"
        let unrelated = #","metadata":{"path":"outer","note":"wrapper fixture"}}"#
        let input: String
        switch shape {
        case "string": input = #"{"name":"list_dir","arguments":"# + encoded + unrelated
        case "function":
            input = #"{"function":{"name":"list_dir","arguments":"# + encoded + #"}"# + unrelated
        case "shorthand": input = name + " " + selected
        default: input = #"{"name":"list_dir",""# + shape + #"":"# + selected + unrelated
        }
        let native = try #require(StreamingToolCallCardLogic.card(
            name: name, arguments: selected, startedAt: began, now: began, truncatedByLimit: false))
        let text = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n" + input, startedAt: began, now: began.addingTimeInterval(3)))
        #expect(text.target == native.target)
        #expect(text.bytes == native.bytes)
        #expect(text.bytes == selected.utf8.count)
        #expect(text.elapsed == 3)
        #expect(text.preview.isEmpty)
        #expect(!native.preview.isEmpty)
    }

    @Test("Append and edit keep the same UTF-8 body and recognized path",
          arguments: ["append_file", "edit_file"])
    func fileBodyProjectionUnchanged(name: String) throws {
        let selected = name == "edit_file"
            ? #"{"file_path":"a.txt","new_string":"тест😀","old_string":"previous"}"#
            : #"{"path":"a.txt","content":"тест😀"}"#
        let wrapped = #"{"name":""# + name + #"","args":"# + selected + #","metadata":{"content":"wrong"}}"#
        let native = try #require(StreamingToolCallCardLogic.card(
            name: name, arguments: selected, startedAt: began, now: began, truncatedByLimit: false))
        let text = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n" + wrapped, startedAt: began, now: began))
        #expect(native.target == "a.txt")
        #expect(text.target == native.target)
        #expect(text.bytes == native.bytes)
        #expect(text.bytes == "тест😀".utf8.count)
        #expect(text.preview == native.preview)
        #expect(text.preview == "тест😀")
    }

    @Test("Incomplete selected arguments retain bytes without showing raw text")
    func partialOrdinaryToolHasScopedProgress() throws {
        let selected = #"{"path":"папка"#
        let wrapped = #"{"name":"list_dir","args":"# + selected
        let card = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n" + wrapped, startedAt: began, now: began.addingTimeInterval(4),
            truncatedByLimit: true))
        #expect(card.target == "папка")
        #expect(card.bytes == selected.utf8.count)
        #expect(card.elapsed == 4)
        #expect(card.preview.isEmpty)
        #expect(card.truncatedByLimit)
    }

    @Test("Large selected argument objects retain exact bytes and no raw text")
    func largeCompletedArgumentProgress() throws {
        let selected = #"{"path":"a.txt","label":""# + String(repeating: "я😀", count: 20_000) + "\"}"
        let prefix = "```tool\n" + #"{"name":"list_dir","args":"# + selected
        for suffix in ["", #","metadata":{"content":"do not count"}}"#] {
            let card = try #require(StreamingToolCallCardLogic.card(
                from: prefix + suffix, startedAt: began, now: began))
            #expect(card.target == "a.txt")
            #expect(card.bytes == selected.utf8.count)
            #expect(card.preview.isEmpty)
        }
    }

    @Test("An oversized malformed shape only contributes display progress")
    func largeMalformedArgumentIsNotAValidCall() throws {
        let selected = #"{"path":"a.txt","label":""# + String(repeating: "я😀", count: 20_000) + #"","broken":}"#
        let block = #"{"name":"list_dir","args":"# + selected + "}"
        let card = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n" + block, startedAt: began, now: began))
        #expect(card.bytes == selected.utf8.count)
        #expect(card.target == "a.txt")
        #expect(card.preview.isEmpty)
        #expect(WebToolProtocolEmulator.decodeSingleCall(block) == nil)
    }

    @Test("Unselected or malformed data is not a text tool preview",
          arguments: [
            #"{"name":"list_dir","metadata":{"path":"outer"}}"#,
            #"{"name":"list_dir","args":"not an argument object","metadata":{"path":"outer"}}"#,
            #"{"name":"list_dir","args":{"path":},"arguments":{"path":"fallback must not override"}}"#
          ])
    func ignoresMetadataAndMalformedArguments(input: String) throws {
        let card = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n" + input, startedAt: began, now: began))
        #expect(card.bytes == 0)
        #expect(card.target == nil)
        #expect(card.preview.isEmpty)
    }

    @Test("Live directory cards do not invent an execution default or select conflicting paths",
          arguments: ["{}", #"{"metadata":{"path":"outer"}}"#, #"{"path":null}"#,
                      #"{"path":""}"#, #"{"path":".","folder":"elsewhere"}"#])
    func liveDirectoryWithoutObservedPath(arguments: String) throws {
        let native = try #require(StreamingToolCallCardLogic.card(
            name: "list_dir", arguments: arguments, startedAt: began, now: began, truncatedByLimit: false))
        let text = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n" + #"{"name":"list_dir","args":"# + arguments + "}",
            startedAt: began, now: began))
        #expect(native.target == nil)
        #expect(text.target == nil)
        #expect(native.bytes == arguments.utf8.count)
        #expect(text.bytes == native.bytes)
        #expect(text.preview.isEmpty)
        #expect(ListDirectoryPathArguments.normalized([:])["path"] == ".")
    }

    @Test("An explicit directory path remains visible through canonical or alias spelling",
          arguments: ["path", "folder", "file-path"])
    func liveDirectoryWithExplicitPath(key: String) throws {
        for expected in [".", "docs/пример"] {
            let arguments = "{\"" + key + "\":\"" + expected + "\"}"
            let native = try #require(StreamingToolCallCardLogic.card(
                name: "list_dir", arguments: arguments, startedAt: began, now: began, truncatedByLimit: false))
            let text = try #require(StreamingToolCallCardLogic.card(
                from: "```tool\n" + #"{"name":"list_dir","args":"# + arguments + "}",
                startedAt: began, now: began))
            #expect(native.target == expected)
            #expect(text.target == expected)
            #expect(text.bytes == native.bytes)
        }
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
