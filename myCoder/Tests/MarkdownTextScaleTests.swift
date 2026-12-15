import Testing
import Foundation
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

@MainActor
@Suite("Markdown Text Scale")
struct MarkdownTextScaleTests {

    @Test("Markdown text accepts custom base font size")
    func customFontSize() {
        let view = MarkdownText(text: "Hello", fontSize: 12)
        #expect(view.fontSize == 12)
    }

    @Test("Default markdown font size is 14")
    func defaultFontSize() {
        let view = MarkdownText(text: "Hello")
        #expect(view.fontSize == 14)
    }
}
