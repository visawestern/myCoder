import Foundation

import MyCoderCore
import MyCoderStorage
/// The raw/formatted switch on a message (user directive 2026-11-03, п.3).
///
/// The old control existed to make a formatted answer selectable as one block
/// of plain text. That is no longer the job: the button now swaps the rendered
/// answer for the raw wire response and back, sitting next to resend/retry.
/// Pure, so the icon and availability rules are testable without the UI.
package enum RawAnswerToggleLogic {

    /// Any message with something to show can be switched: a rendered answer,
    /// raw wire events, or both. An empty placeholder cannot.
    /// - Input: `messageText` — String, `rawEvents` — [String]?
    /// - Output: Bool
    /// - What: Any message with something to show can be switched: a rendered answer, raw wire events, or both. An empty placeholder cannot.
    /// - Dependencies: нет
    package static func canToggle(messageText: String, rawEvents: [String]?) -> Bool {
        if !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return !(rawEvents ?? []).isEmpty
    }

    /// Formatted → raw shows a code icon; raw → formatted shows a text icon.
    /// - Input: `isRaw` — Bool
    /// - Output: String
    /// - What: Formatted → raw shows a code icon; raw → formatted shows a text icon.
    /// - Dependencies: нет
    package static func icon(isRaw: Bool) -> String {
        isRaw ? "text.alignleft" : "chevron.left.forwardslash.chevron.right"
    }

    /// - Input: `isRaw` — показан ли сырой ответ.
    /// - Output: ключ подсказки для текущего режима.
    /// - What: выбирает между `.locFormatted` и `.locRawText`.
    /// - Dependencies: `AppLocalizationKey`.
    package static func tooltipKey(isRaw: Bool) -> AppLocalizationKey {
        isRaw ? .locFormatted : .locRawText
    }

    /// - Input: `isRaw`.
    /// - Output: противоположное значение.
    /// - What: переключает режим отображения ответа.
    /// - Dependencies: нет.
    package static func toggled(isRaw: Bool) -> Bool {
        !isRaw
    }
}
