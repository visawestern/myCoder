import Foundation

/// Чистая логика числовой строки настроек: кламп и разбор поля.
package enum SettingsNumberLogic {
    /// - Input: значение и допустимый диапазон.
    /// - Output: значение в границах диапазона.
    /// - What: кламп.
    /// - Dependencies: нет.
    package static func clamped(_ value: Int, in range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// Разобрать текст поля; nil — не число (значение не меняется).
    /// - Input: текст поля и диапазон.
    /// - Output: число в диапазоне или nil.
    /// - What: разбор целого с обрезкой пробелов и клампом.
    /// - Dependencies: `clamped`.
    package static func parsed(_ text: String, in range: ClosedRange<Int>) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed) else { return nil }
        return clamped(value, in: range)
    }

    /// Order consumed by the row: decrement button, editable value, increment button.
    package enum Control: CaseIterable, Hashable {
        case decrement, field, increment

        /// - Input: the setting's already localized title and explicit language.
        /// - Output: the visible control's spoken label, without reading global settings.
        /// - What: derives the label from the same control that determines its step direction.
        /// - Dependencies: LocalizationRuntime's explicit-language resolver.
        package func accessibilityLabel(title: String, language: AppLanguage) -> String {
            let key: AppLocalizationKey
            switch self {
            case .decrement: key = .settingsNumberDecreaseAccessibility
            case .field: return title
            case .increment: key = .settingsNumberIncreaseAccessibility
            }
            let format = LocalizationRuntime.t(key.rawValue, language: language)
            return String(format: format, title)
        }
    }

    /// - Input: a control, the committed value, focused draft (if any), and allowed range.
    /// - Output: the value to write, or nil when the control cannot step.
    /// - What: a click steps the currently edited number before the focus-loss
    ///   handler can submit it again. Invalid drafts step from the committed value.
    /// - Dependencies: `parsed`, `clamped`.
    package static func step(
        _ control: Control, from committed: Int, draft: String?, in range: ClosedRange<Int>
    ) -> Int? {
        let value = draft.flatMap { parsed($0, in: range) } ?? clamped(committed, in: range)
        switch control {
        case .decrement: return value > range.lowerBound ? value - 1 : nil
        case .increment: return value < range.upperBound ? value + 1 : nil
        case .field: return nil
        }
    }
}

/// Shared edit transitions used by the actual SwiftUI field and step buttons.
package struct SettingsNumberEditState {
    package var text: String

    package init(text: String = "") {
        self.text = text
    }

    /// - Input: committed value and allowed range.
    /// - Output: a valid replacement if the draft parses.
    /// - What: normalizes the draft even when the binding is unchanged.
    /// - Dependencies: `SettingsNumberLogic.parsed`.
    package mutating func commit(current: Int, in range: ClosedRange<Int>) -> Int? {
        let parsed = SettingsNumberLogic.parsed(text, in: range)
        text = String(parsed ?? current)
        return parsed
    }

    /// - Input: pressed control, committed value, focus flag and allowed range.
    /// - Output: a replacement only if the edit can move in that direction.
    /// - What: updates the draft and bound value together on a step.
    /// - Dependencies: `nextValue`.
    package mutating func step(
        _ control: SettingsNumberLogic.Control, current: Int, focused: Bool, in range: ClosedRange<Int>
    ) -> Int? {
        guard let value = nextValue(control, current: current, focused: focused, in: range) else { return nil }
        text = String(value)
        return value
    }

    /// - Input: proposed control, current value, focus flag and range.
    /// - Output: its next value for enabling a button; leaves the draft untouched.
    /// - What: considers the pending draft only when the text field owns focus.
    /// - Dependencies: `SettingsNumberLogic.step`.
    package func nextValue(
        _ control: SettingsNumberLogic.Control, current: Int, focused: Bool, in range: ClosedRange<Int>
    ) -> Int? {
        SettingsNumberLogic.step(control, from: current, draft: focused ? text : nil, in: range)
    }
}
