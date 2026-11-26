import Foundation
import Testing
import CoreGraphics
@testable import myCoder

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
