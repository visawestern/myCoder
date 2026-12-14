import CoreGraphics

/// Максимальная высота поля ввода промпта.
///
/// Поле растёт вместе с текстом, а не прокручивается внутри себя. Жёсткие
/// 72 pt включали внутреннюю прокрутку уже на пятой строке — пользователь
/// видел «автопрокрутку» на каждой новой строке. Теперь потолок привязан к
/// высоте панели чата: обычный промпт (десятки строк) остаётся видимым
/// целиком, прокрутка включается только у текста выше 60% окна.
package enum ComposerHeightLogic {

    /// Доля панели чата, которую может занять поле ввода.
    package static let panelFraction: CGFloat = 0.6

    /// Ниже четырёхстрочного бюджета не опускаемся даже в маленьком окне.
    package static let floorHeight: CGFloat = InputLayout.textMaxHeight

    /// - Input: `panelHeight` — высота панели чата (0 — ещё не измерена).
    /// - Output: максимальная высота поля в pt.
    /// - What: 60% панели, но не меньше `floorHeight`; неизвестная панель
    ///   даёт прежний четырёхстрочный бюджет.
    /// - Dependencies: `InputLayout.textMaxHeight`.
    package static func maxHeight(panelHeight: CGFloat) -> CGFloat {
        guard panelHeight > 0 else { return floorHeight }
        return max(floorHeight, (panelHeight * panelFraction).rounded())
    }
}
