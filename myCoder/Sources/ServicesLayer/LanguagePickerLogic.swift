import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure logic backing the custom language dropdown with flags (plan Раздел 2 Блок 4).
package enum LanguagePickerLogic {
    /// All selectable languages in display order.
    package static var allLanguages: [AppLanguage] { AppLanguage.allCases }

    /// A dropdown row: flag + native name + selected check (plan Блок 4 п.34).
    package struct Row: Equatable {
        package let language: AppLanguage
        package let flag: String
        package let nativeName: String
        package let isSelected: Bool
        /// VoiceOver label combines flag meaning + name (plan Блок 4 п.39).
        package var accessibilityLabel: String { "\(nativeName) language" }
    }

    /// - Input: `selected` — текущий язык.
    /// - Output: строки списка языков с флагом выбора.
    /// - What: разворачивает `allLanguages` в модели строк для пикера.
    /// - Dependencies: `allLanguages`, `Row`, `AppLanguage`.
    package static func rows(selected: AppLanguage) -> [Row] {
        allLanguages.map {
            Row(language: $0, flag: $0.flag, nativeName: $0.nativeName, isSelected: $0 == selected)
        }
    }

    /// Filter rows by a search query over native name or raw key (plan Блок 4 п.35).
    /// - Input: `rows` — [Row], `query` — String
    /// - Output: [Row]
    /// - What: Filter rows by a search query over native name or raw key (plan Блок 4 п.35).
    /// - Dependencies: `Row`
    package static func filter(_ rows: [Row], query: String) -> [Row] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter {
            $0.nativeName.lowercased().contains(q) || $0.language.rawValue.lowercased().contains(q)
        }
    }
}
