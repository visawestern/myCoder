import Testing
@testable import MyCoderCore

@Suite("Numeric settings editor")
struct SettingsNumberLogicTests {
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

    @Test("Numeric row controls put the editable value between the two buttons")
    func controlOrder() {
        #expect(SettingsNumberLogic.Control.allCases == [.decrement, .field, .increment])
    }

    @Test("Localized control labels preserve the field name and describe the same numerical action")
    func localizedControlSemantics() throws {
        let title = "Fixture Ω 25% %@"
        // Independent, fully expanded label expectations: not the production
        // translation table or its formatting function under test.
        let expected = [
            "en": ["Decrease \(title)", title, "Increase \(title)"],
            "ru": ["Уменьшить: \(title)", title, "Увеличить: \(title)"],
            "es": ["Reducir: \(title)", title, "Aumentar: \(title)"],
            "fr": ["Diminuer : \(title)", title, "Augmenter : \(title)"],
            "de": ["\(title) verringern", title, "\(title) erhöhen"],
            "zh": ["减小\(title)", title, "增大\(title)"],
            "ja": ["\(title)を減らす", title, "\(title)を増やす"],
            "ko": ["\(title) 줄이기", title, "\(title) 늘리기"],
            "pt": ["Diminuir: \(title)", title, "Aumentar: \(title)"],
            "ar": ["تقليل: \(title)", title, "زيادة: \(title)"]
        ]
        var seen = Set<String>()
        for language in AppLanguage.allCases {
            let code = String(try #require(language.localeIdentifier.split(separator: "_").first))
            let labels = try #require(expected[code], "Missing independent label oracle for \(language)")
            #expect(seen.insert(code).inserted)
            let controls = SettingsNumberLogic.Control.allCases
            let actual = controls.map { $0.accessibilityLabel(title: title, language: language) }
            #expect(actual == labels, "Labels for \(language)")
            #expect(Set(actual).count == 3)

            let actions = controls.map { SettingsNumberLogic.step($0, from: 4, draft: nil, in: 1...5) }
            #expect(actions == [3, nil, 5])
        }
        #expect(seen == Set(expected.keys))
    }

    @Test("Click and focus-loss order cannot overwrite the increment with a stale draft",
          arguments: [false, true])
    func stepAndBlur(blurFirst: Bool) {
        let range = 1...5
        var edit = SettingsNumberEditState(text: " 3 ")
        var value = 2
        if blurFirst {
            value = edit.commit(current: value, in: range) ?? value
        }
        #expect(edit.nextValue(.increment, current: value, focused: !blurFirst, in: range) == 4)
        value = edit.step(.increment, current: value, focused: !blurFirst, in: range) ?? value
        #expect(value == 4)
        #expect(edit.text == "4")
        value = edit.commit(current: value, in: range) ?? value
        #expect(value == 4)
        #expect(edit.text == "4")
    }

    @Test("An unavailable control cannot write; a bad draft resets to the accepted value")
    func noOpAndReset() {
        var edit = SettingsNumberEditState(text: "bad draft")
        #expect(edit.step(.field, current: 1, focused: true, in: 1...5) == nil)
        #expect(edit.step(.decrement, current: 1, focused: true, in: 1...5) == nil)
        #expect(edit.text == "bad draft")
        #expect(edit.commit(current: 1, in: 1...5) == nil)
        #expect(edit.text == "1")
    }

    @Test("Bad drafts step from committed value; valid drafts cannot cross range",
          arguments: [5, 50])
    func rejectsInvalidOrOutOfBounds(upperBound: Int) {
        let range = 1...upperBound
        #expect(SettingsNumberLogic.step(.increment, from: 2, draft: "oops", in: range) == 3)
        #expect(SettingsNumberLogic.step(.decrement, from: 2, draft: "  ", in: range) == 1)
        #expect(SettingsNumberLogic.step(.decrement, from: 2, draft: "-1", in: range) == nil)
        #expect(SettingsNumberLogic.step(.increment, from: 2, draft: "999", in: range) == nil)
        #expect(SettingsNumberLogic.step(.decrement, from: upperBound, draft: "999", in: range) == upperBound - 1)
    }

    @Test("At machine-integer limits stepping saturates without overflow")
    func protectsIntegerBoundary() {
        let range = Int.min...Int.max
        #expect(SettingsNumberLogic.step(.decrement, from: Int.min, draft: nil, in: range) == nil)
        #expect(SettingsNumberLogic.step(.increment, from: Int.max, draft: nil, in: range) == nil)
        #expect(SettingsNumberLogic.step(.decrement, from: Int.max, draft: nil, in: range) == Int.max - 1)
        #expect(SettingsNumberLogic.step(.increment, from: Int.min, draft: nil, in: range) == Int.min + 1)
    }
}
