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

extension StreamingToolCardFenceTests {
    @Test("Последний кусок пересёк 4 КиБ и закрыл вызов. В консоли остаётся ровно одна отметка")
    func thresholdOnClosingChunk() {
        var progress = StreamingToolProgress()
        let head = "```tool write_file " + args + String(repeating: "я", count: 2047)
        let first = progress.update(text: head, now: now)
        #expect(first.isEmpty)
        let end = head + "я\"}\n```\n"
        let log = progress.update(text: end, now: now.addingTimeInterval(1))
        #expect(log == ["streaming write_file: 4.0 KB"])
        #expect(progress.cards.isEmpty)
        let extra = progress.update(text: end + "Готово", now: now.addingTimeInterval(2))
        #expect(extra.isEmpty)
    }

    @Test("Поздний length не повторяет пороги уже закрытой записи")
    func delayedTruncationAfterClosingChunk() throws {
        var progress = StreamingToolProgress()
        let head = "```tool write_file " + args + String(repeating: "A", count: 4095)
        _ = progress.update(text: head, now: now)
        let closed = head + "B\"}\n```"
        let logs = progress.update(text: closed, now: now.addingTimeInterval(5))
        #expect(logs == ["streaming write_file: 4.0 KB"])
        let final = progress.update(text: closed, cut: true, now: now.addingTimeInterval(7))
        #expect(final.count == 1)
        let card = try #require(progress.cards.first)
        #expect(card.truncatedByLimit)
        #expect(card.elapsed == 7)
    }

    @Test("Две записи между обновлениями UI не делят таймер или счётчик")
    func resetWhenCallChangesInOneChunk() throws {
        var progress = StreamingToolProgress()
        let first = "```tool write_file " + args + String(repeating: "я", count: 2048)
        let firstLog = progress.update(text: first, now: now)
        #expect(firstLog.count == 1)
        let second = first + "\"}\n```\n" + first
        let secondLog = progress.update(text: second, now: now.addingTimeInterval(8))
        #expect(secondLog.count == 1)
        let newCard = try #require(progress.cards.first)
        #expect(newCard.elapsed == 0)
        #expect(newCard.bytes == 4096)
    }

    @Test("При length даже закрытый JSON помечен как оборванный, таймер остановлен")
    func closedBlockSuppressedByProviderLimit() throws {
        var progress = StreamingToolProgress()
        let head = "```tool write_file " + args + "partial"
        _ = progress.update(text: head, now: now)
        let live = try #require(progress.cards.first)
        #expect(live.displayHeadline(after: 4).contains("4 s"))
        _ = progress.update(text: head + "\"}\n```", cut: true, now: now.addingTimeInterval(8))
        let cut = try #require(progress.cards.first)
        #expect(cut.truncatedByLimit)
        #expect(cut.displayHeadline(after: 5) == cut.truncatedHeadline)
        #expect(cut.elapsed == 8)
    }

    @Test("Higher-priority argument aliases do not repeat progress for one fence")
    func argumentAliasSwitchKeepsMilestones() {
        var progress = StreamingToolProgress()
        let lower = #"{"path":"old","detail":""# + String(repeating: "a", count: 4200) + "\"}"
        let first = "```tool\n" + #"{"name":"list_dir","parameters":"# + lower
        let higher = #"{"path":"new""#
        let switched = first + #","args":"# + higher
        let regrown = switched + #","detail":""# + String(repeating: "b", count: 4200)
        let advanced = regrown + String(repeating: "c", count: 4200) + "\"}}"
        let milestone = "streaming list_dir: 4.0 KB"

        #expect(progress.update(text: first, now: now) == [milestone])
        #expect(progress.cards.first?.bytes == lower.utf8.count)
        #expect(progress.update(text: switched, now: now).isEmpty)
        #expect(progress.cards.first?.bytes == higher.utf8.count)
        #expect(progress.cards.first?.target == "new")
        #expect(progress.update(text: regrown, now: now).isEmpty)
        #expect(progress.cards.first?.bytes == regrown.utf8.count - first.utf8.count - #","args":"#.utf8.count)
        #expect(progress.update(text: advanced, now: now) == ["streaming list_dir: 8.0 KB"])

        let closed = advanced + "\n```"
        #expect(progress.update(text: closed, now: now).isEmpty)
        #expect(progress.cards.isEmpty)
        let cut = progress.update(text: closed, cut: true, now: now)
        #expect(cut.count == 1)
        #expect(cut.first?.contains("cut by the output limit") == true)
        #expect(progress.update(text: closed, cut: true, now: now).isEmpty)
        #expect(progress.update(text: closed + "\n" + first, now: now) == [milestone])
    }
}
