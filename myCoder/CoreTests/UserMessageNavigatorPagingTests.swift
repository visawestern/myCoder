import Foundation
import Testing
@testable import MyCoderCore
import MyCoderTestSupport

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

    // Keep one real SwiftUI wiring guard until a mounted test activates
    // the arrows and dots. Model tests alone cannot catch a disconnected view.
    @Test("Стрелки и кружки реального навигатора вызывают разные действия")
    func viewKeepsPagingWiring() throws {
        let source = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Components/UserMessageNavigator.swift")
        let code = source.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined()
            .filter { !$0.isWhitespace }
        let controls = try #require(code.range(of: "packagevarbody:someView"))
        let list = try #require(code.range(of: "privatefuncnavigatorList", range: controls.upperBound..<code.endIndex))
        let body = code[controls.upperBound..<list.lowerBound]
        #expect(body.contains("moveCursor(direction:.up,using:scrollProxy)"))
        #expect(body.contains("moveCursor(direction:.down,using:scrollProxy)"))
        #expect(body.contains(".padding(.bottom,UserMessageNavigatorMetrics.stepGap)"))
        #expect(body.contains(".padding(.top,UserMessageNavigatorMetrics.stepGap)"))
        #expect(body.contains(".frame(width:UserMessageNavigatorMetrics.width)"))

        let center = try #require(code.range(of: "privatefuncscheduleCenter"))
        let step = try #require(code.range(of: "privatefuncmoveCursor", range: center.upperBound..<code.endIndex))
        let button = try #require(code.range(of: "privatefuncstepButton", range: step.upperBound..<code.endIndex))
        let dot = try #require(code.range(of: "privatefuncnavigatorButton", range: button.upperBound..<code.endIndex))
        let label = try #require(code.range(of: "privatefuncnavigatorLabel", range: dot.upperBound..<code.endIndex))
        #expect(code[center.upperBound..<step.lowerBound].contains(
            "guardletid=paging.cursorID??currentMessageID,!isHoveringList"))
        #expect(code[step.upperBound..<button.lowerBound].contains(
            "paging.step(direction,entries:entries,currentID:currentMessageID)"))
        #expect(!code[step.upperBound..<button.lowerBound].contains("onSelect"))
        #expect(code[button.upperBound..<dot.lowerBound].contains(
            ".interfaceFont(size:UserMessageNavigatorMetrics.stepFontSize,weight:.semibold)"))
        #expect(code[button.upperBound..<dot.lowerBound].contains(
            ".frame(width:UserMessageNavigatorMetrics.stepSize.width,height:UserMessageNavigatorMetrics.stepSize.height)"))
        #expect(code[dot.upperBound..<label.lowerBound].contains(
            "letselection=paging.select(entry.id)selection.dispatch(to:onSelect)"))
        #expect(code.contains("paging.window(entries:entries,currentID:currentMessageID)"))
    }

    private func entries(_ count: Int) -> [UserMessageIndexEntry] {
        (0..<count).map { UserMessageIndexEntry(id: "m\($0)", ordinal: $0 + 1, preview: "") }
    }
}
