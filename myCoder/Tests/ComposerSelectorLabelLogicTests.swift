import Testing
import Foundation
@testable import myCoder

@Suite("ComposerSelectorLabelLogic — метки селектов композера")
struct ComposerSelectorLabelLogicTests {
    @Test("провайдер: 20 символов, модель: 40")
    func limits() {
        #expect(ComposerSelectorLabelLogic.maxLength == 20)
        #expect(ComposerSelectorLabelLogic.modelMaxLength == 40)
        #expect(ComposerSelectorLabelLogic.modelMaxLength > ComposerSelectorLabelLogic.maxLength)
    }

    @Test("модель до 40 символов показывается целиком")
    func modelFullUpTo40() {
        let name = "Qwen3.6-35B-A3B-Q4_K_M-GGUF"
        #expect(name.count <= 40)
        #expect(ComposerSelectorLabelLogic.truncateModel(name) == name)
        let exact = String(repeating: "m", count: 40)
        #expect(ComposerSelectorLabelLogic.truncateModel(exact) == exact)
    }

    @Test("модель длиннее 40 символов режется с сохранением концов")
    func modelOver40() {
        let name = "Qwen3.6-35B-A3B-GGUF-Q4_K_M-very-long-ident"
        let out = ComposerSelectorLabelLogic.truncateModel(name)
        #expect(out.count == 40)
        #expect(out.contains("…"))
        #expect(out.hasPrefix("Qwen3.6"))
        #expect(out.hasSuffix("-long-ident"))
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
