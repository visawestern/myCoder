import Foundation
import CoreGraphics

/// Раскладка встроенного браузера в чате (пользовательское требование):
/// мини-окно — 20% ширины и высоты чата, раскрытие — весь чат.
enum BrowserPanelLayoutLogic {
    /// Доля чата, занимаемая мини-окном.
    static let miniFraction: CGFloat = 0.2
    /// Раскрытое окно занимает весь чат (вкладка браузера), не половину.
    static let expandedFraction: CGFloat = 1.0

    /// Размер PiP по размерам чата.
    ///
    /// - Input: ширина и высота доступной области чата в points.
    /// - Output: размер мини-окна (20% по каждой оси).
    /// - What: умножает каждую ось на долю, обрезая negatives до нуля.
    /// - Dependencies: CoreGraphics.
    static func miniSize(chatWidth: CGFloat, chatHeight: CGFloat) -> CGSize {
        CGSize(width: max(0, chatWidth) * miniFraction,
               height: max(0, chatHeight) * miniFraction)
    }
}
