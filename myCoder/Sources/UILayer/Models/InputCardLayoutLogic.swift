import CoreGraphics

/// Layout + motion for the empty-state sci-fi input capsule.
package enum InputCardLayoutLogic {
    package static let contentHorizontalPadding: CGFloat = 14
    package static let capsuleCornerRadius: CGFloat = 22
    package static let headerExpansionTravel: CGFloat = 42
    package static let footerExpansionTravel: CGFloat = 46
    package static let sectionSpacing: CGFloat = 0

    /// - Input: прогресс и величина хода.
    /// - Output: смещение заголовка.
    /// - What: линейно уменьшает ход по прогрессу (0...1).
    /// - Dependencies: `clamped`, `headerExpansionTravel`.
    package static func headerExpansionOffset(progress: CGFloat, travel: CGFloat = headerExpansionTravel) -> CGFloat {
        (1 - clamped(progress)) * travel
    }

    /// - Input: прогресс и величина хода.
    /// - Output: отрицательное смещение футера.
    /// - What: линейно уменьшает ход по прогрессу (0...1).
    /// - Dependencies: `clamped`, `footerExpansionTravel`.
    package static func footerExpansionOffset(progress: CGFloat, travel: CGFloat = footerExpansionTravel) -> CGFloat {
        -((1 - clamped(progress)) * travel)
    }

    /// - Input: прогресс.
    /// - Output: прозрачность 0...1.
    /// - What: Double от clamped-прогресса.
    /// - Dependencies: `clamped`.
    package static func sectionOpacity(progress: CGFloat) -> Double {
        Double(clamped(progress))
    }

    /// - Input: `value`.
    /// - Output: значение в 0...1.
    /// - What: ограничивает диапазоном.
    /// - Dependencies: нет.
    private static func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }
}
