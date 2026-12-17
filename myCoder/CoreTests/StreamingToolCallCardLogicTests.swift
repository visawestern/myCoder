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
