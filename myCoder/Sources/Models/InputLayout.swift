import CoreGraphics

enum InputLayout {
    static let cardMaxWidth: CGFloat = 520
    /// Предел ширины метки селекта в композере: длинное gguf-id обрезается
    /// посередине, а не раздувает окно шире экрана (живой прогон 2026-11-21).
    static let composerSelectorMaxWidth: CGFloat = 140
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
