import SwiftUI

private struct ComposerSelectorCompactKey: EnvironmentKey {
    package static let defaultValue = false
}

extension EnvironmentValues {
    /// S11: тулбару тесно — второстепенные селекты показывают только иконку.
    package var composerSelectorCompact: Bool {
        get { self[ComposerSelectorCompactKey.self] }
        set { self[ComposerSelectorCompactKey.self] = newValue }
    }
}

extension View {
    /// Единый вид селекта нижнего тулбара (S11, owner 2026-12-12).
    ///
    /// - Input: ширина-потолок селекта.
    /// - Output: селект с одинаковым шрифтом, прижатый влево, не шире потолка.
    /// - What: у меню `.borderlessButton` AppKit рисует метку своим шрифтом
    ///   и игнорирует шрифт внутреннего текста — поэтому «Кодинг» и
    ///   провайдер были крупнее остальных. Шрифт ставится на сам селект.
    ///   Рамка `maxWidth` + `fixedSize` даёт ширину по метке, но не больше
    ///   потолка: пустых полей вокруг коротких меток больше нет, а длинная
    ///   метка обрезается, не раздвигая тулбар.
    /// - Dependencies: `interfaceFont`.
    package func composerSelectorChrome(maxWidth: CGFloat) -> some View {
        self
            .interfaceFont(size: 11)
            .lineLimit(1)
            .frame(maxWidth: maxWidth, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .clipped()
    }
}

private struct ComposerChipWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = InputLayout.composerSelectorMaxWidth
}

extension EnvironmentValues {
    /// Maximum width of the entire bordered control, including both insets.
    var composerChipWidth: CGFloat {
        get { self[ComposerChipWidthKey.self] }
        set { self[ComposerChipWidthKey.self] = newValue }
    }
}

/// Keep the border and its padding inside the label so the whole chip is clickable.
private struct ComposerChip: ViewModifier {
    @Environment(\.composerChipWidth) private var width
    @Environment(\.interfaceFontScale) private var scale
    let appearance: PassiveRenderAppearance?

    /// - Input: the label and toolbar dimensions from the environment.
    /// - Output: the whole bordered button label.
    /// - What: fit the text inside the scaled insets and keep the border clickable.
    /// - Dependencies: ComposerToolbarLayout, interfaceFontScale.
    func body(content: Content) -> some View {
        let outline = RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
        let inset = (width <= ComposerToolbarLayout.compactSelectorWidth * scale ? 6 : 8) * scale
        content
            .lineLimit(1)
            .frame(maxWidth: max(1, width - 2 * inset))
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, inset)
            .frame(minWidth: min(width, 30 * scale), minHeight: 24 * scale)
            .background(outline.fill((appearance?.color(\.brand) ?? Color.mimo.brand).opacity(0.05)))
            .overlay(outline.strokeBorder((appearance?.color(\.textSecondary) ?? Color.mimo.textSecondary).opacity(0.45), lineWidth: 1)
                .allowsHitTesting(false))
            .contentShape(outline)
    }
}

extension View {
    /// - Input: a route, provider or model selector label.
    /// - Output: a bounded chip with a shared baseline and visible outline.
    /// - What: apply the toolbar's individual width budget without clipping the border.
    /// - Dependencies: ComposerChip.
    func composerChip(appearance: PassiveRenderAppearance? = nil) -> some View {
        modifier(ComposerChip(appearance: appearance))
    }
}
