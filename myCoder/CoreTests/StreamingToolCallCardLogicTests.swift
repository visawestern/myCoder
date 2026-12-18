import Testing
import Foundation
@testable import MyCoderCore

@Suite("Живая карточка вызова в стриме (книга, п. 7.1)")
struct StreamingToolCallCardLogicTests {

    private let started = Date(timeIntervalSince1970: 1_000)

    @Test("Незакрытый блок появляется на первом куске и считает размер")
    func cardAppearsWithFirstChunk() throws {
        let partial = "Сейчас запишу файл.\n```tool\n{\"name\": \"write_file\", \"args\": {\"path\": \"aquarium.html\", \"content\": \"<html>"
        let card = try #require(StreamingToolCallCardLogic.card(
            from: partial, startedAt: started, now: started.addingTimeInterval(38)))
        #expect(card.toolName == "write_file")
        #expect(card.target == "aquarium.html")
        #expect(card.bytes > 0)
        #expect(card.elapsed == 38)
        #expect(!card.truncatedByLimit)
    }

    @Test("Размер и время растут вместе с кусками, превью показывает хвост")
    func cardGrows() throws {
        let head = "```tool\n{\"name\": \"write_file\", \"args\": {\"path\": \"a.txt\", \"content\": \"line1\\nline2\\n"
        let small = try #require(StreamingToolCallCardLogic.card(from: head, startedAt: started, now: started))
        let big = try #require(StreamingToolCallCardLogic.card(
            from: head + "line3\\nline4", startedAt: started, now: started.addingTimeInterval(12)))
        #expect(big.bytes > small.bytes)
        #expect(big.elapsed > small.elapsed)
        #expect(big.preview.contains("line4"))
    }

    @Test("Закрытый блок карточку убирает: дальше обычный спойлер вызова")
    func closedBlockHasNoCard() {
        let text = "```tool\n{\"name\": \"write_file\", \"args\": {\"path\": \"a.txt\", \"content\": \"x\"}}\n```\nготово"
        #expect(StreamingToolCallCardLogic.card(from: text, startedAt: started, now: started) == nil)
        #expect(StreamingToolCallCardLogic.card(from: "просто текст", startedAt: started, now: started) == nil)
    }

    @Test("Сокращённая запись инструмента тоже распознаётся")
    func shorthandForm() throws {
        let card = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\nwrite_file {\"path\": \"b.md\", \"content\": \"# Title",
            startedAt: started, now: started))
        #expect(card.toolName == "write_file")
        #expect(card.target == "b.md")
    }

    @Test("Оборванный лимитом блок помечается (связь с п. 1.1)")
    func truncatedCard() throws {
        let card = try #require(StreamingToolCallCardLogic.card(
            from: "```tool\n{\"name\": \"write_file\", \"args\": {\"path\": \"c.txt\", \"content\": \"half",
            startedAt: started, now: started, truncatedByLimit: true))
        #expect(card.truncatedByLimit)
        #expect(card.truncatedHeadline.contains(card.headline))
        #expect(card.truncatedHeadline != card.headline)
    }

    @Test("Размер для человека читается")
    func sizeText() {
        let small = StreamingToolCard(toolName: "write_file", target: nil, bytes: 812,
                                      elapsed: 0, preview: "", truncatedByLimit: false)
        #expect(small.sizeText == "812 B")
        let medium = StreamingToolCard(toolName: "write_file", target: nil, bytes: 12_700,
                                       elapsed: 0, preview: "", truncatedByLimit: false)
        #expect(medium.sizeText == "12.4 KB")
        #expect(medium.headline.contains("write_file"))
        #expect(medium.headline.contains("12.4 KB"))
    }
}

extension StreamingToolCallCardLogicTests {
    @Test("Путь, байты UTF-8 и хвост берутся из данных файла, не из JSON")
    func byteCountAndEscapedTail() throws {
        let head = "```tool\n" + #"{"name":"write_file","args":{"path":"моя папка/a\"b","content":""#
        let partial = head + #"строка\n1\n2\n\"x\",\uD83D\uDE00\u041"#
        let card = try #require(StreamingToolCallCardLogic.card(from: partial, startedAt: started, now: started))
        #expect(card.target == "моя папка/a\"b")
        #expect(card.preview == "1\n2\n\"x\",😀")
        #expect(card.bytes == "строка\n1\n2\n\"x\",😀".utf8.count)
        let end = try #require(StreamingToolCallCardLogic.card(
            from: partial + #"0"}}"#, startedAt: started, now: started))
        #expect(end.preview.hasSuffix("😀А"))
        #expect(end.bytes == card.bytes + 2)
    }

    @Test("Потоковые аргументы двух вызовов учитываются независимо, без повторных строк")
    func parallelProgress() throws {
        var progress = StreamingToolProgress()
        let head = #"{"path":"new.txt","content":""#
        var calls = [
            NativeToolCall(id: "a", name: "append_file", arguments: head + "А"),
            NativeToolCall(id: "b", name: "edit_file", arguments: #"{"file_path":"other.txt","new_string":"😀"#)
        ]
        let first = progress.update(text: "", calls: calls, now: started)
        #expect(first.isEmpty)
        #expect(progress.cards.map(\.target) == ["new.txt", "other.txt"])
        #expect(progress.cards.map(\.bytes) == [2, 4])
        calls[0].arguments += String(repeating: "X", count: 8191)
        let logs = progress.update(text: "", calls: calls, now: started.addingTimeInterval(9))
        #expect(logs.count == 2)
        #expect(logs.first?.contains("4.0 KB") == true)
        #expect(logs.last?.contains("8.0 KB") == true)
        #expect(progress.cards.first?.elapsed == 9)
        #expect(progress.cards.first?.preview.count == 241)
        #expect(progress.update(text: "", calls: calls, now: started.addingTimeInterval(10)).isEmpty)
        let cut = progress.update(text: "", calls: calls, cut: true, now: started.addingTimeInterval(11))
        #expect(progress.cards.allSatisfy { $0.truncatedByLimit })
        #expect(cut.count == 2)
        #expect(progress.update(text: "", calls: [], now: started.addingTimeInterval(12)).isEmpty)
        #expect(progress.cards.isEmpty)
    }

    @Test("Внутри файла встречается текст ```tool, tool_result не открывает карточку")
    func nestedExample() throws {
        let partial = "```tool\n" + #"{"name":"write_file","args":{"path":"x.md","content":"ex:\n```tool\nhello"#
        let card = try #require(StreamingToolCallCardLogic.card(from: partial, startedAt: started, now: started))
        #expect(card.preview == "ex:\n```tool\nhello")
        #expect(StreamingToolCallCardLogic.lastOpenFence(in: "```tool_result\n{}") == nil)
    }
}
