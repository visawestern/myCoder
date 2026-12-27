import Foundation
import Testing
@testable import MyCoderCore

/// Behavior of the model actually used by both arrows and the dot action.
@Suite("UserMessageNavigator: стрелки выбирают, кружки прыгают")
struct UserMessageNavigatorPagingTests {

    @Test("Кнопки вверх/вниз крупнее кружков и отделены зазором от списка")
    func stepButtonsAreBiggerWithMargins() {
        let step = UserMessageNavigatorMetrics.stepSize
        #expect(step.width == 30 && step.height == 24)
        #expect(step.width > UserMessageNavigatorMetrics.dotSize)
        #expect(step.height > UserMessageNavigatorMetrics.dotSize)
        #expect(UserMessageNavigatorMetrics.stepFontSize == 12)
        #expect(UserMessageNavigatorMetrics.stepGap == 10)
        #expect(UserMessageNavigatorMetrics.width == 36)
    }

    @Test("Стрелки двигают курсор выбора и не прыгают по чату")
    func arrowsMoveCursorOnly() {
        let entries = self.entries(4)
        var paging = UserMessageNavigatorPaging()
        let currentID = "m1"
        #expect(paging.step(.up, entries: entries, currentID: currentID) == "m0")
        #expect(paging.cursorID == "m0")
        #expect(paging.step(.up, entries: entries, currentID: currentID) == nil)
        #expect(paging.step(.down, entries: entries, currentID: currentID) == "m1")
        #expect(paging.step(.down, entries: entries, currentID: currentID) == "m2")
        #expect(paging.step(.down, entries: entries, currentID: currentID) == "m3")
        #expect(paging.step(.down, entries: entries, currentID: currentID) == nil)
        #expect(paging.cursorID == "m3")
    }

    @Test("Клик по кружку передаёт точный ID и фиксирует курсор")
    func dotTapStillJumps() {
        var paging = UserMessageNavigatorPaging()
        let entries = self.entries(4)
        var chatJumps: [String] = []
        let first = paging.select("m2")
        #expect(paging.cursorID == "m2")
        #expect(chatJumps.isEmpty)
        first.dispatch {
            #expect(paging.cursorID == "m2")
            chatJumps.append($0)
        }
        #expect(chatJumps == ["m2"])

        // Moving the selected dot never calls the chat handler.
        #expect(paging.step(.up, entries: entries, currentID: "m2") == "m1")
        #expect(chatJumps == ["m2"])
        let second = paging.select("m1")
        second.dispatch { chatJumps.append($0) }
        #expect(chatJumps == ["m2", "m1"])
    }

    @Test("Окно пагинатора строится вокруг курсора, а не только текущего сообщения")
    func windowFollowsCursor() {
        var paging = UserMessageNavigatorPaging()
        let entries = self.entries(200)
        #expect(paging.window(entries: entries, currentID: "m100") == 70..<131)
        _ = paging.select("m160")
        #expect(paging.window(entries: entries, currentID: "m100") == 130..<191)
        #expect(paging.step(.up, entries: entries, currentID: "m100") == "m159")
        #expect(paging.window(entries: entries, currentID: "m100") == 129..<190)
        paging.follow("m159")
        #expect(paging.cursorID == "m159")
        paging.follow("m99")
        #expect(paging.cursorID == nil)
        #expect(paging.window(entries: entries, currentID: "m99") == 69..<130)
    }

    @Test("Пустой индекс не двигается; потерянный курсор следует за текущим сообщением")
    func emptyAndStaleIndex() {
        var paging = UserMessageNavigatorPaging()
        #expect(paging.window(entries: [], currentID: nil).isEmpty)
        #expect(paging.step(.down, entries: [], currentID: nil) == nil)
        let entries = self.entries(4)
        _ = paging.select("old-chat-id")
        #expect(paging.step(.down, entries: entries, currentID: "m0") == "m1")
    }

    @Test("Без позиции шаг вверх выбирает последний номер, вниз — первый")
    func missingPositionStartsAtEdge() {
        let entries = self.entries(4)
        var fresh = UserMessageNavigatorPaging()
        #expect(fresh.step(.up, entries: entries, currentID: nil) == "m3")
        #expect(fresh.cursorID == "m3")

        var stale = UserMessageNavigatorPaging()
        _ = stale.select("old-chat-id")
        #expect(stale.step(.down, entries: entries, currentID: "old-visible-id") == "m0")
        #expect(stale.cursorID == "m0")
    }

    @Test("На длинной истории окно и стрелки согласованы с хвостом и ручным курсором")
    func longIndexSharesTailAndCursorPosition() {
        let entries = self.entries(20_000)
        let latest = "m19999"
        var paging = UserMessageNavigatorPaging()
        #expect(paging.effectiveIndex(entries: entries, currentID: latest) == 19_999)
        #expect(paging.window(entries: entries, currentID: latest) == 19_969..<20_000)
        #expect(paging.step(.down, entries: entries, currentID: latest) == nil)
        #expect(paging.step(.up, entries: entries, currentID: latest) == "m19998")

        _ = paging.select("m1")
        #expect(paging.effectiveIndex(entries: entries, currentID: latest) == 1)
        #expect(paging.step(.down, entries: entries, currentID: latest) == "m2")
        paging.follow(latest)
        #expect(paging.cursorID == nil)
        #expect(paging.effectiveIndex(entries: entries, currentID: latest) == 19_999)
    }

    @Test("Побайтово разные сохранённые ID не выбирают чужой кружок")
    func exactIdentityKeepsCanonicallyEquivalentRowsDistinct() {
        let earlier = "m-é"
        let latest = "m-e\u{301}"
        let entries = [
            UserMessageIndexEntry(id: earlier, ordinal: 1, preview: ""),
            UserMessageIndexEntry(id: latest, ordinal: 2, preview: "")
        ]
        var paging = UserMessageNavigatorPaging()
        #expect(paging.effectiveIndex(entries: entries, currentID: earlier) == 0)
        #expect(paging.effectiveIndex(entries: entries, currentID: latest) == 1)

        _ = paging.select(earlier)
        #expect(paging.effectiveIndex(entries: entries, currentID: latest) == 0)
        let next = paging.step(.down, entries: entries, currentID: latest)
        #expect(next?.utf8.elementsEqual(latest.utf8) == true)
        paging.follow(earlier)
        #expect(paging.cursorID == nil)
    }

    private func entries(_ count: Int) -> [UserMessageIndexEntry] {
        (0..<count).map { UserMessageIndexEntry(id: "m\($0)", ordinal: $0 + 1, preview: "") }
    }
}
