import Testing
import Foundation
@testable import MyCoderCore

/// Навигатор по сообщениям пользователя: фильтрация user-сообщений,
/// превью (обрезка и нормализация пробелов), номера кнопок и шаги
/// перехода.
@MainActor
@Suite("Логика навигатора по сообщениям (UserMessageNavigatorLogic)")
struct UserMessageNavigatorLogicTests {

    private func message(_ id: String, role: MessageRole = .user, content: String = "", files: [FileInfo]? = nil) -> Message {
        Message(id: id, role: role, content: content, files: files)
    }

    @Test("userMessages: только user-сообщения с непустым превью")
    func userMessagesFilter() {
        let messages = [
            message("a", content: "привет"),
            message("b", role: .assistant, content: "ответ"),
            message("c", content: "   "),
            message("d", content: "", files: [FileInfo(name: "file.txt", type: .unknown, path: "/tmp/file.txt")])
        ]
        let users = UserMessageNavigatorLogic.userMessages(messages)
        #expect(users.map(\.id) == ["a", "d"])
        #expect(UserMessageNavigatorLogic.userMessageCount(messages) == 2)
    }

    @Test("currentUserMessageID: nil при пустом visible/frames")
    func currentIDGuards() {
        #expect(UserMessageNavigatorLogic.currentUserMessageID(visibleRect: nil, frames: [:], messages: []) == nil)
        #expect(UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 0, width: 100, height: 0),
            frames: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
            messages: [message("a", content: "x")]) == nil)
        #expect(UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            frames: [:], messages: []) == nil)
    }

    @Test("currentUserMessageID: полоса содержит midY / last above / fallback first")
    func currentIDBranches() {
        let a = message("a", content: "x")
        let b = message("b", content: "y")
        let frames = [
            "a": CGRect(x: 0, y: 0, width: 100, height: 50),
            "b": CGRect(x: 0, y: 50, width: 100, height: 50)
        ]
        // viewport midY=75 → полоса b
        #expect(UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 50, width: 100, height: 50),
            frames: frames, messages: [a, b]) == "b")
        // viewport midY=200 → обе полосы выше → last above = b
        #expect(UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 175, width: 100, height: 50),
            frames: frames, messages: [a, b]) == "b")
        // кадр с height=0 отфильтровывается → fallback first валидный
        let badFrames = ["a": CGRect(x: 0, y: 0, width: 100, height: 0),
                         "b": CGRect(x: 0, y: 50, width: 100, height: 50)]
        #expect(UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 0, width: 100, height: 20),
            frames: badFrames, messages: [a, b]) == "b")
    }

    @Test("Превью обрезается и схлопывает пробелы")
    func previewNormalizesAndTruncates() {
        #expect(UserMessageNavigatorLogic.preview(for: message("1", content: "a  b\nc")) == "a b c")
        let long = String(repeating: "x", count: 200)
        let preview = UserMessageNavigatorLogic.preview(for: message("2", content: long))
        #expect(preview.hasSuffix("…"))
        #expect(preview.count <= 101)
    }

    @Test("Превью использует имена файлов, когда текста нет")
    func previewFallsBackToFiles() {
        let m = message("3", content: "", files: [
            FileInfo(name: "a.txt", type: .unknown, path: "/tmp/a.txt"),
            FileInfo(name: "b.txt", type: .unknown, path: "/tmp/b.txt")
        ])
        #expect(UserMessageNavigatorLogic.preview(for: m) == "a.txt, b.txt")
    }

    @Test("Номера кнопок учитывают offset")
    func buttonTitles() {
        #expect(UserMessageNavigatorLogic.buttonTitle(index: 0) == "1")
        #expect(UserMessageNavigatorLogic.buttonTitle(index: 2, offset: 5) == "8")
    }

    @Test("steppedIndex ходит по списку, останавливаясь на границах")
    func steppedIndexBounds() {
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 0, direction: .up, messageCount: 3) == nil)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 0, direction: .down, messageCount: 3) == 1)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 2, direction: .down, messageCount: 3) == nil)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 2, direction: .up, messageCount: 3) == 1)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 0, direction: .down, messageCount: 0) == nil)
    }

    /// A character sequence that counts how much of it was actually read.
    /// The navigator must not walk a megabyte-long message on every render —
    /// that froze the whole app when a huge paste was opened.
    private final class CountingCharacters: Sequence, @unchecked Sendable {
        private let text: String
        private(set) var consumed = 0

        init(_ text: String) { self.text = text }

        struct Iterator: IteratorProtocol {
            let text: String
            let owner: CountingCharacters
            var index: String.Index

            mutating func next() -> Character? {
                guard index < text.endIndex else { return nil }
                defer { index = text.index(after: index) }
                owner.consumed += 1
                return text[index]
            }
        }

        func makeIterator() -> Iterator {
            Iterator(text: text, owner: self, index: text.startIndex)
        }
    }

    @Test("Нормализация превью читает только начало сообщения")
    func previewScanStopsAtTheLimit() {
        let huge = String(repeating: "a ", count: 200_000)
        let counter = CountingCharacters(huge)
        let result = UserMessageNavigatorLogic.normalizedPrefix(counter, limit: 100)
        #expect(result.text.count <= 100)
        #expect(result.hasMore)
        // The whole message is 400k characters — the scan must stop early.
        #expect(counter.consumed <= 250)
    }

    @Test("Превью огромного сообщения остаётся коротким")
    func previewOfHugeMessage() {
        let huge = String(repeating: "word ", count: 100_000)
        let preview = UserMessageNavigatorLogic.preview(for: message("big", content: huge))
        #expect(preview.hasSuffix("…"))
        #expect(preview.count <= 101)
    }

    // MARK: - U7: центрирование текущего сообщения

    @Test("Длинный список получает отступ, чтобы первая/последняя запись центрировалась")
    func longListGetsCenteringPadding() {
        // 23+ сообщений — список выше вьюпорта навигатора (~280pt).
        #expect(UserMessageNavigatorLogic.verticalPadding(itemCount: 23) == 120)
        #expect(UserMessageNavigatorLogic.verticalPadding(itemCount: 12) == 120)
    }

    @Test("Короткий список не получает пустых полей")
    func shortListHasNoPadding() {
        #expect(UserMessageNavigatorLogic.verticalPadding(itemCount: 11) == 0)
        #expect(UserMessageNavigatorLogic.verticalPadding(itemCount: 1) == 0)
        #expect(UserMessageNavigatorLogic.verticalPadding(itemCount: 0) == 0)
    }

    // MARK: - U8: оконный список навигатора (гарантированное центрирование)

    @Test("Окно вокруг текущего индекса, сжатое к краям")
    func windowRangeClampsToEdges() {
        // Всего 100 записей, радиус 30.
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 50, total: 100, radius: 30) == 20..<81)
        // У начала — окно начинается с 0, активная не в точном центре.
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 1, total: 100, radius: 30) == 0..<32)
        // У конца — окно заканчивается на total.
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 98, total: 100, radius: 30) == 68..<100)
    }

    @Test("Короткий список не режется окном")
    func windowRangeShortList() {
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 2, total: 5, radius: 30) == 0..<5)
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 0, total: 1, radius: 30) == 0..<1)
    }

    @Test("Пустой список даёт пустое окно")
    func windowRangeEmpty() {
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 0, total: 0, radius: 30).isEmpty)
    }

    @Test("Активный индекс всегда внутри окна")
    func windowAlwaysContainsCurrent() {
        for current in [0, 1, 25, 49, 50, 99, 100] {
            let window = UserMessageNavigatorLogic.windowRange(currentIndex: current, total: 101, radius: 30)
            #expect(window.contains(current), "window \(window) must contain \(current)")
        }
    }

    @Test("Верхняя вставка = число пропущенных записей × высота")
    func topInsetHeight() {
        #expect(UserMessageNavigatorLogic.topInsetHeight(windowStart: 20, itemHeight: 23) == 460)
        #expect(UserMessageNavigatorLogic.topInsetHeight(windowStart: 0, itemHeight: 23) == 0)
    }

    @Test("Нижняя вставка = число пропущенных записей × высота")
    func bottomInsetHeight() {
        #expect(UserMessageNavigatorLogic.bottomInsetHeight(windowEnd: 81, total: 100, itemHeight: 23) == 437)
        #expect(UserMessageNavigatorLogic.bottomInsetHeight(windowEnd: 100, total: 100, itemHeight: 23) == 0)
    }
}
