import Foundation

/// Геометрия курсорных прямоугольников для кликабельных токенов (пути,
/// ссылки). Чистые функции — переносимы и тестируемы отдельно от AppKit.
package enum CursorRectGeometry {

    /// Расширяет прямоугольник курсора на `inset` со всех сторон и обрезает
    /// по границам `bounds`. Убирает зазоры между глифами, где AppKit иначе
    /// показал бы текстовый курсор поверх «пальца».
    ///
    /// Вход: исходный прямоугольник, отступ, границы.
    /// Выход: расширенный и ограниченный прямоугольник.
    /// Зависимости: нет (CoreGraphics-геометрия).
    package static func expanded(_ rect: NSRect, by inset: CGFloat, within bounds: NSRect) -> NSRect {
        rect.insetBy(dx: -inset, dy: -inset).intersection(bounds)
    }
}
