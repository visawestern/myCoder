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
