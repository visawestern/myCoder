import Foundation

/// Formatting stays independent of the system locale and the active window.
/// The composer supplies the language chosen in the app's settings.
package enum ModelRoutingLabelLogic {
    package static let maxModelLabelLength = 20

    /// - Input: assignment ID and the selected interface language.
    /// - Output: a localized description for the single-model mode.
    /// - What: keep the abbreviated assignment in the hint, outside the chip title.
    /// - Dependencies: LocalizationRuntime, truncated.
    package static func single(model: String, language: AppLanguage) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? "—" : truncated(trimmed, limit: maxModelLabelLength)
        return String(format: LocalizationRuntime.t("Single: %@", language: language), value)
    }

    /// - Input: ready role count, optional total and the selected interface language.
    /// - Output: a localized title including readiness.
    /// - What: omit the denominator for an empty route chain.
    /// - Dependencies: LocalizationRuntime.
    package static func perRole(ready: Int, total: Int, language: AppLanguage) -> String {
        let count = total > 0 ? "\(ready)/\(total)" : "\(ready)"
        return String(format: LocalizationRuntime.t("Routes: %@", language: language), count)
    }

    /// Обрезка строки посередине с многоточием; не удлиняет исходную строку.
    ///
    /// Вход: строка и предел длины.
    /// Выход: строка не длиннее предела, либо исходная если она короче.
    /// Зависимости: только Foundation.
    /// - Input: `text` — String, `limit` — Int
    /// - Output: String
    /// - What: Обрезка строки посередине с многоточием; не удлиняет исходную строку.
    /// - Dependencies: нет
    package static func truncated(_ text: String, limit: Int = maxModelLabelLength) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit >= 1, trimmed.count > limit else { return trimmed }
        return "\(trimmed.prefix(limit - 1))…"
    }
}