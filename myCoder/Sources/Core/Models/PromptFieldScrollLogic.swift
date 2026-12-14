import CoreGraphics

/// Позиция прокрутки внутри поля ввода промпта.
///
/// AppKit прокручивает text view к каретке на каждом изменении текста. Когда
/// текст целиком помещается в поле, этот сдвиг не нужен: живой дефект
/// 2026-12-05 — поле «само прокручивалось» на 2 pt даже на двух строках,
/// хотя места хватало с запасом. Смещение считается здесь, в чистой функции,
/// чтобы правило было покрыто тестами.
package enum PromptFieldScrollLogic {

    /// - Input: `proposed` — смещение, выбранное AppKit, чтобы показать
    ///   каретку; высота документа и видимой области поля.
    /// - Output: смещение в допустимом диапазоне
    ///   `[0, documentHeight - clipHeight]`; 0, если текст помещается целиком.
    /// - What: отбрасывает прокрутку за пределы документа и отрицательные
    ///   значения. Не даёт короткому тексту уехать вверх.
    /// - Dependencies: нет.
    package static func clampedOffset(proposed: CGFloat,
                              documentHeight: CGFloat,
                              clipHeight: CGFloat) -> CGFloat {
        let maxOffset = max(0, documentHeight - clipHeight)
        return min(max(0, proposed), maxOffset)
    }
}
