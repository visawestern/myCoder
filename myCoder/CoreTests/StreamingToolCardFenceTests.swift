import Foundation
import Testing
@testable import MyCoderCore

@Suite("Границы текстовой карточки в потоке")
struct StreamingToolCardFenceTests {
    private let now = Date(timeIntervalSince1970: 100)
    private let args = #"{"path":"note.md","content":""#

    @Test("Карточка не исчезает, когда внутри файла допечатано объяснение маркера")
    func inlineExampleDuringWrite() throws {
        var progress = StreamingToolProgress()
        let head = "Записываю:\n```tool\nwrite_file " + args
        let first = "Обозначение: "
        let rest = "```tool означает блок данных"
        _ = progress.update(text: head + first, now: now)
        #expect(progress.cards.first?.bytes == first.utf8.count)
        _ = progress.update(text: head + first + rest, now: now.addingTimeInterval(3))
        let card = try #require(progress.cards.first)
        #expect(card.toolName == "write_file")
        #expect(card.target == "note.md")
        #expect(card.preview == first + rest)
        #expect(card.bytes == (first + rest).utf8.count)
        #expect(card.elapsed == 3)
        _ = progress.update(text: head + first + rest + "\"}\n```\nГотово", now: now)
        #expect(progress.cards.isEmpty)
    }

    @Test("Описание синтаксиса в обычном абзаце не открывает карточку")
    func inlineOutsideTool() {
        var progress = StreamingToolProgress()
        _ = progress.update(text: "Пример: ```tool write_file " + args + "x", now: now)
        #expect(progress.cards.isEmpty)
    }

    @Test("На отдельной строке после закрытой записи может начаться следующая сокращённая запись")
    func nextRealOpener() throws {
        var progress = StreamingToolProgress()
        let previous = "```tool write_file " + args + "x\"}\n```\n"
        let next = "  ```tool write_file " + #"{"path":"second.md","content":"Я"#
        _ = progress.update(text: previous + next, now: now)
        let card = try #require(progress.cards.first)
        #expect(card.target == "second.md")
        #expect(card.bytes == 2)
    }

    @Test("CRLF и горизонтальные отступы не меняют сокращённый вызов")
    func horizontalWhitespace() throws {
        var progress = StreamingToolProgress()
        let text = "вступление\r\n\t```tool \t\r\nwrite_file\t" + args + "й"
        _ = progress.update(text: text, now: now)
        #expect(try #require(progress.cards.first).bytes == 2)
        _ = progress.update(text: text + "\"}\r\n \t``` \t\r\n", now: now)
        #expect(progress.cards.isEmpty)
    }

    @Test("Пример внутри Markdown-блока не рисует карточку до настоящего вызова",
          arguments: ["```swift", "````markdown", "~~~text"])
    func fencedExample(wrapper: String) throws {
        var progress = StreamingToolProgress()
        let call = "```tool write_file " + args + "x"
        let example = wrapper + "\n" + call
        _ = progress.update(text: example, now: now)
        #expect(progress.cards.isEmpty)
        let closing = wrapper.prefix(while: { $0 == wrapper.first })
        _ = progress.update(text: example + "\n" + closing + "\n" + call, now: now)
        #expect(try #require(progress.cards.first).target == "note.md")
    }
}
