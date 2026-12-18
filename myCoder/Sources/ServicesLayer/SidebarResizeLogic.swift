import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure, testable logic for sidebar resize (plan Раздел 11 Блок 1).
package enum SidebarResizeLogic {
    package static let defaultWidth: Double = 260
    package static let minWidth: Double = 200
    package static let maxWidth: Double = 420

    /// Clamp a proposed width to the allowed bounds.
    /// - Input: `width` — Double, `min` — Double, `max` — Double
    /// - Output: Double
    /// - What: Clamp a proposed width to the allowed bounds.
    /// - Dependencies: `Swift.min`, `Swift.max`
    package static func clamp(_ width: Double, min: Double = minWidth, max: Double = maxWidth) -> Double {
        Swift.min(max, Swift.max(min, width))
    }

    /// Apply a drag translation to the current width and return the clamped result.
    /// - Input: `width` — Double, `translation` — Double, `min` — Double, `max` — Double
    /// - Output: Double
    /// - What: Apply a drag translation to the current width and return the clamped result.
    /// - Dependencies: нет
    package static func applyDrag(current width: Double, translation: Double, min: Double = minWidth, max: Double = maxWidth) -> Double {
        clamp(width + translation, min: min, max: max)
    }

    /// Reset to the default width.
    /// - Input: нет
    /// - Output: Double
    /// - What: Reset to the default width.
    /// - Dependencies: нет
    package static func reset() -> Double { defaultWidth }

    /// Консоль чата — свой правый сайдбар с изменяемой шириной (owner 2026-12-17).
    package static let consoleDefaultWidth: Double = 380
    package static let consoleMinWidth: Double = 280
    package static let consoleMaxWidth: Double = 760

    /// - Input: ширина в начале перетаскивания, сдвиг мыши по X, границы.
    /// - Output: новая ширина в пределах границ.
    /// - What: для панели у правого края окна: ручка слева от панели, тянем
    ///   влево (сдвиг < 0) — панель шире, вправо — уже.
    /// - Dependencies: `clamp`.
    package static func applyTrailingDrag(current width: Double, translation: Double,
                                          min: Double = consoleMinWidth,
                                          max: Double = consoleMaxWidth) -> Double {
        clamp(width - translation, min: min, max: max)
    }
}
