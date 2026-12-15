import Foundation
import Testing

@testable import myCoder
import MyCoderTestSupport

/// Числовые настройки «− поле +» (owner report 2026-12-14): значение
/// видно текстовым полем, кнопки по бокам, кламп по диапазону.
struct SettingsNumberRowTests {

    @Test("Кламп: ниже и выше диапазона")
    func clampedBounds() {
        #expect(SettingsNumberLogic.clamped(0, in: 1...5) == 1)
        #expect(SettingsNumberLogic.clamped(9, in: 1...5) == 5)
        #expect(SettingsNumberLogic.clamped(3, in: 1...5) == 3)
        #expect(SettingsNumberLogic.clamped(51, in: 1...50) == 50)
    }

    @Test("Разбор поля: число клампится, мусор — nil")
    func parsedField() {
        #expect(SettingsNumberLogic.parsed("4", in: 1...5) == 4)
        #expect(SettingsNumberLogic.parsed("99", in: 1...5) == 5)
        #expect(SettingsNumberLogic.parsed(" 2 ", in: 1...50) == 2)
        #expect(SettingsNumberLogic.parsed("abc", in: 1...5) == nil)
        #expect(SettingsNumberLogic.parsed("", in: 1...5) == nil)
    }

    @Test("Настройки агента: число — полем между −/+, не Stepper")
    func agentSettingsUseNumberRow() throws {
        let source = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Settings/AgentSettingsView.swift")
        #expect(!source.contains("Stepper(value:"))
        #expect(source.contains("SettingsNumberRow("))
        #expect(source.contains("range: 1...5"))
        #expect(source.contains("range: 1...50"))
    }

    @Test("Строка настроек: кнопки −/+ по бокам текстового поля")
    func numberRowShape() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SettingsView.swift")
        let section = try #require(
            source.components(separatedBy: "struct SettingsNumberRow").dropFirst().first)
        #expect(section.contains("TextField(\"\", text: $text)"))
        #expect(section.contains("\"minus\""))
        #expect(section.contains("\"plus\""))
        // Порядок: минус, поле, плюс.
        let minus = try #require(section.range(of: "\"minus\""))
        let field = try #require(section.range(of: "TextField("))
        let plus = try #require(section.range(of: "\"plus\""))
        #expect(minus.lowerBound < field.lowerBound
            && field.lowerBound < plus.lowerBound)
    }
}
