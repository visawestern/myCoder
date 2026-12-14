import CoreGraphics

package enum InputLayout {
    /// Карточка должна вмещать селекты с метками до 20 символов.
    package static let cardMaxWidth: CGFloat = 680
    /// Ширина селекта провайдера/варианта/маршрутизации: 20 символов.
    package static let composerSelectorMaxWidth: CGFloat = 160
    /// Ширина селекта модели: те же 20 символов, что у остальных селектов.
    package static let modelSelectorMaxWidth: CGFloat = 160
    /// Минимум текстового селекта тулбара: ~10 символов на 11pt шрифте
    /// плюс иконка и шеврон (owner 2026-12-12: метки резались и налезали
    /// друг на друга при минимуме 68pt).
    package static let selectorMinWidth: CGFloat = 88
    /// Минимум коротких селектов (режим агента, вариант модели).
    package static let compactSelectorMinWidth: CGFloat = 72
    /// Минимум иконки-селекта без текстовой метки (режим контекста).
    package static let iconSelectorMinWidth: CGFloat = 36
    /// Зазор между элементами тулбара композера.
    package static let toolbarSpacing: CGFloat = 6

    /// Ширина одного текстового селекта тулбара по измеренной ширине:
    /// остаток после резерва (плюс, иконка контекста, кнопка отправки, зазоры)
    /// делится поровну, но не выше `composerSelectorMaxWidth` и не ниже
    /// ~8 символов — на узкой карточке селекты ужимаются пропорционально,
    /// а не налезают друг на друга.
    ///
    /// - Input: ширина тулбара, число текстовых селектов, доп. резерв (кнопка параметров).
    /// - Output: ширина одного селекта в пунктах.
    /// - What: при карточке 680pt и пяти селектах даёт ~103pt — больше
    ///   селект-минимума в 10 символов.
    /// - Dependencies: `iconSelectorMinWidth`, `toolbarSpacing`, `composerSelectorMaxWidth`.
    package static func allocatedSelectorWidth(containerWidth: CGFloat,
                                       textSelectorCount: Int,
                                       reservedExtra: CGFloat = 0) -> CGFloat {
        guard textSelectorCount > 0 else { return selectorMinWidth }
        let reserved = 20 + iconSelectorMinWidth + 28 + toolbarSpacing * 9 + reservedExtra
        let share = (containerWidth - reserved) / CGFloat(textSelectorCount)
        return min(max(share, 56), composerSelectorMaxWidth)
    }
    package static let cardContentPadding: CGFloat = 14
    package static let capsuleCornerRadius: CGFloat = 22
    package static let textMinHeight: CGFloat = 24
    package static let textMaxHeight: CGFloat = 72
    package static let compactTextHeight: CGFloat = 36
    package static let textLineLimit = 4
    package static let toolbarVerticalPadding: CGFloat = 8
    package static let toolbarHorizontalPadding: CGFloat = 12
    package static let sectionSpacing: CGFloat = 0
}
