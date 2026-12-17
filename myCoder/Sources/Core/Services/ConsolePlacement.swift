import Foundation

/// Где показывать консоль чата (книга/владелец 17.12): справа в сайдбаре или
/// внизу вместе с терминалом. Выбор хранится между запусками и переключается
/// кнопкой в шапке самой консоли.
package enum ConsolePlacement: String, CaseIterable, Sendable {
    case rightSidebar
    case bottomPanel

    /// - Input: нет.
    /// - Output: подпись для меню/подсказки.
    /// - What: короткое имя положения.
    /// - Dependencies: `L.t`.
    package var label: String {
        switch self {
        case .rightSidebar: return L.t("Right sidebar")
        case .bottomPanel: return L.t("Bottom, with the terminal")
        }
    }

    /// - Input: нет.
    /// - Output: иконка переключения в шапке консоли.
    /// - What: arrow.down.to.line для правого сайдбара (перевести вниз),
    ///   arrow.right.to.line для нижнего (перевести вправо).
    /// - Dependencies: нет.
    package var toggleIcon: String {
        self == .rightSidebar ? "arrow.down.to.line" : "arrow.right.to.line"
    }

    /// - Input: нет.
    /// - Output: другое положение.
    /// - What: переключатель в шапке консоли.
    /// - Dependencies: нет.
    package var toggled: ConsolePlacement {
        self == .rightSidebar ? .bottomPanel : .rightSidebar
    }
}
