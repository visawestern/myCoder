import Foundation
import Testing
import CoreGraphics
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// PiP браузера занимает ровно 20% ширины и высоты чата; по клику
/// открывается полноценная вкладка браузера на весь чат.
@Suite("Browser panel layout")
struct BrowserPanelLayoutLogicTests {

    @Test func miniIsTwentyPercentOfChat() {
        let size = BrowserPanelLayoutLogic.miniSize(chatWidth: 1000, chatHeight: 800)
        #expect(size.width == 200)
        #expect(size.height == 160)
    }

    @Test func miniScalesWithSmallAndLargeChat() {
        #expect(BrowserPanelLayoutLogic.miniSize(chatWidth: 600, chatHeight: 400) == CGSize(width: 120, height: 80))
        #expect(BrowserPanelLayoutLogic.miniSize(chatWidth: 2400, chatHeight: 1600) == CGSize(width: 480, height: 320))
    }

    @Test func miniNeverNegative() {
        let size = BrowserPanelLayoutLogic.miniSize(chatWidth: -10, chatHeight: -10)
        #expect(size.width >= 0)
        #expect(size.height >= 0)
    }

    @Test func expansionUsesFullChatNotHalf() {
        #expect(BrowserPanelLayoutLogic.expandedFraction == 1.0)
    }
}

/// Мини-окно браузера можно перетаскивать: смещение считается от исходного
/// угла (правый нижний, отступы 16/64) и не выпускает окно за пределы чата.
@Suite("Browser minimap drag")
struct BrowserMinimapDragTests {
    let area = CGSize(width: 1000, height: 800)
    let panel = CGSize(width: 200, height: 184)

    @Test func smallMoveIsKeptAsIs() {
        let offset = BrowserPanelLayoutLogic.clampedMiniOffset(
            CGSize(width: -300, height: -200), panel: panel, area: area)
        #expect(offset == CGSize(width: -300, height: -200))
    }

    @Test func cannotLeaveChatToTheLeftOrTop() {
        let offset = BrowserPanelLayoutLogic.clampedMiniOffset(
            CGSize(width: -5000, height: -5000), panel: panel, area: area)
        // Левый край окна = 0: 1000 - 16 - 200 = 784; верх = 800 - 64 - 184 = 552.
        #expect(offset == CGSize(width: -784, height: -552))
    }

    @Test func cannotLeaveChatToTheRightOrBottom() {
        let offset = BrowserPanelLayoutLogic.clampedMiniOffset(
            CGSize(width: 5000, height: 5000), panel: panel, area: area)
        // Правый край вплотную к краю чата, низ вплотную к низу.
        #expect(offset == CGSize(width: 16, height: 64))
    }

    @Test func shrinkingChatPullsSavedPositionBackInside() {
        let saved = CGSize(width: -784, height: -552)
        let offset = BrowserPanelLayoutLogic.clampedMiniOffset(
            saved, panel: CGSize(width: 120, height: 104), area: CGSize(width: 600, height: 400))
        #expect(offset == CGSize(width: -464, height: -232))
    }

    @Test func panelLargerThanChatStaysAtDefaultCorner() {
        let offset = BrowserPanelLayoutLogic.clampedMiniOffset(
            CGSize(width: -50, height: -50), panel: CGSize(width: 900, height: 900),
            area: CGSize(width: 300, height: 300))
        #expect(offset == .zero)
    }

    @Test func garbageOffsetFallsBackToDefaultCorner() {
        let offset = BrowserPanelLayoutLogic.clampedMiniOffset(
            CGSize(width: CGFloat.nan, height: CGFloat.infinity), panel: panel, area: area)
        #expect(offset == .zero)
    }
}
