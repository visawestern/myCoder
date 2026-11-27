import CoreGraphics

enum InputLayout {
    /// Карточка должна вмещать 20 символов провайдера и 40 символов модели.
    static let cardMaxWidth: CGFloat = 680
    /// Ширина селекта провайдера/варианта/маршрутизации: 20 символов.
    static let composerSelectorMaxWidth: CGFloat = 160
    /// Ширина селекта модели: 40 символов (требование пользователя 2026-11-27).
    static let modelSelectorMaxWidth: CGFloat = 280
    static let cardContentPadding: CGFloat = 14
    static let capsuleCornerRadius: CGFloat = 22
    static let textMinHeight: CGFloat = 24
    static let textMaxHeight: CGFloat = 72
    static let compactTextHeight: CGFloat = 36
    static let textLineLimit = 4
    static let toolbarVerticalPadding: CGFloat = 8
    static let toolbarHorizontalPadding: CGFloat = 12
    static let sectionSpacing: CGFloat = 0
}
