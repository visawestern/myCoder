import Testing
import Foundation
@testable import myCoder

@Suite("ComposerSelectorLabelLogic — метки селектов композера")
struct ComposerSelectorLabelLogicTests {
    @Test("лимит — 20 символов: полное имя до 20, усечение только длиннее")
    func limit() {
        #expect(ComposerSelectorLabelLogic.maxLength == 20)
    }

    @Test("короткая метка не меняется")
    func shortUnchanged() {
        #expect(ComposerSelectorLabelLogic.truncate("gpt-4o") == "gpt-4o")
    }

    @Test("ровно 20 символов не меняется")
    func exactUnchanged() {
        let s = String(repeating: "a", count: 20)
        #expect(ComposerSelectorLabelLogic.truncate(s) == s)
    }

    @Test("21 символ обрезается до 20 с эллипсисом посередине")
    func overLimit() {
        let s = String(repeating: "a", count: 21)
        let out = ComposerSelectorLabelLogic.truncate(s)
        #expect(out.count == 20)
        #expect(out.contains("…"))
    }

    @Test("концы сохраняются (идентификатор модели читаем)")
    func keepsEdges() {
        let s = "qwen2.5-coder-32b-instruct-gguf-Q4_K_M"
        let out = ComposerSelectorLabelLogic.truncate(s)
        #expect(out.count == 20)
        #expect(out.hasPrefix("qwen2.5"))
        #expect(out.hasSuffix("Q4_K_M"))
    }

    @Test("пустая метка")
    func empty() {
        #expect(ComposerSelectorLabelLogic.truncate("") == "")
    }

    @Test(".slider.horizontal.3 иконка的不 трогается — только текст")
    func unicodeGraphemes() {
        let s = String(repeating: "🐱", count: 30)
        let out = ComposerSelectorLabelLogic.truncate(s)
        #expect(out.count == 20)
    }
}
