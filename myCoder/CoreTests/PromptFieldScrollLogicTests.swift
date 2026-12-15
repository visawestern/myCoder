import Testing
import CoreGraphics
@testable import MyCoderCore

@Suite("Prompt field scroll")
struct PromptFieldScrollLogicTests {
    @Test("Text that fits is never scrolled")
    func fitsStaysAtTop() {
        // AppKit сам сдвигает clip на 2 pt, показывая каретку в конце
        // двухстрочного текста, хотя он целиком помещается в поле.
        #expect(PromptFieldScrollLogic.clampedOffset(
            proposed: 2, documentHeight: 34, clipHeight: 38) == 0)
        #expect(PromptFieldScrollLogic.clampedOffset(
            proposed: 19, documentHeight: 34, clipHeight: 38) == 0)
    }

    @Test("Overflow is clamped to the real content range")
    func overflowClamped() {
        #expect(PromptFieldScrollLogic.clampedOffset(
            proposed: 19, documentHeight: 85, clipHeight: 72) == 13)
        #expect(PromptFieldScrollLogic.clampedOffset(
            proposed: 4, documentHeight: 85, clipHeight: 72) == 4)
    }

    @Test("Negative and degenerate input is safe")
    func degenerateInput() {
        #expect(PromptFieldScrollLogic.clampedOffset(
            proposed: -8, documentHeight: 85, clipHeight: 72) == 0)
        #expect(PromptFieldScrollLogic.clampedOffset(
            proposed: 5, documentHeight: 40, clipHeight: 72) == 0)
        #expect(PromptFieldScrollLogic.clampedOffset(
            proposed: 5, documentHeight: 0, clipHeight: 0) == 0)
    }
}
