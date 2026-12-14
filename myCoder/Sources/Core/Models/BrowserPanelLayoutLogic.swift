import Foundation
import CoreGraphics

/// Раскладка встроенного браузера в чате (пользовательское требование):
/// мини-окно — 20% ширины и высоты чата, раскрытие — весь чат.
package enum BrowserPanelLayoutLogic {
    /// Доля чата, занимаемая мини-окном.
    package static let miniFraction: CGFloat = 0.2
    /// Раскрытое окно занимает весь чат (вкладка браузера), не половину.
    package static let expandedFraction: CGFloat = 1.0

    /// Размер PiP по размерам чата.
    ///
    /// - Input: ширина и высота доступной области чата в points.
    /// - Output: размер мини-окна (20% по каждой оси).
    /// - What: умножает каждую ось на долю, обрезая negatives до нуля.
    /// - Dependencies: CoreGraphics.
    package static func miniSize(chatWidth: CGFloat, chatHeight: CGFloat) -> CGSize {
        CGSize(width: max(0, chatWidth) * miniFraction,
               height: max(0, chatHeight) * miniFraction)
    }

    /// Отступы мини-окна от правого и нижнего края чата в исходном положении.
    package static let miniTrailingInset: CGFloat = 16
    package static let miniBottomInset: CGFloat = 64

    /// Смещение перетаскиваемого мини-окна, не выпускающее его из чата.
    ///
    /// - Input: `proposed` — желаемое смещение от исходного угла (отрицательное —
    ///   влево/вверх); `panel` — размер мини-окна с заголовком; `area` — размер чата.
    /// - Output: смещение, при котором окно целиком внутри чата.
    /// - What: по каждой оси ограничивает смещение так, чтобы левый/верхний край
    ///   был ≥ 0, а правый/нижний ≤ края чата. Ось, на которой окно не помещается,
    ///   и нечисловое смещение (NaN/∞) возвращаются в исходный угол (0).
    /// - Dependencies: CoreGraphics.
    package static func clampedMiniOffset(_ proposed: CGSize, panel: CGSize, area: CGSize) -> CGSize {
        CGSize(width: clampAxis(proposed.width, panel: panel.width, area: area.width, inset: miniTrailingInset),
               height: clampAxis(proposed.height, panel: panel.height, area: area.height, inset: miniBottomInset))
    }

    /// Ограничивает смещение по одной оси.
    ///
    /// - Input: желаемое смещение, размер окна и чата по оси, исходный отступ.
    /// - Output: смещение в диапазоне [-(area - inset - panel), inset] или 0.
    /// - What: 0, если окно не помещается или значение не конечное.
    /// - Dependencies: нет.
    private static func clampAxis(_ value: CGFloat, panel: CGFloat, area: CGFloat, inset: CGFloat) -> CGFloat {
        guard value.isFinite, panel.isFinite, area.isFinite, panel <= area else { return 0 }
        let lower = -(area - inset - panel)
        guard lower <= inset else { return 0 }
        return min(max(value, lower), inset)
    }
}
