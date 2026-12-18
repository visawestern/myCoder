import SwiftUI

private struct InterfaceFontScaleKey: EnvironmentKey {
    package static let defaultValue: CGFloat = 1.0
}

extension EnvironmentValues {
    package var interfaceFontScale: CGFloat {
        get { self[InterfaceFontScaleKey.self] }
        set { self[InterfaceFontScaleKey.self] = newValue }
    }
}

package enum InterfaceTypography {
    /// - Input: базовый размер и масштаб.
    /// - Output: округлённое произведение.
    /// - What: единое масштабирование типографики.
    /// - Dependencies: нет.
    package static func scaled(_ base: CGFloat, scale: CGFloat) -> CGFloat {
        (base * scale).rounded(.toNearestOrAwayFromZero)
    }

    /// - Input: размер, вес, дизайн, масштаб.
    /// - Output: системный шрифт.
    /// - What: масштабирует размер и делегирует `.system`.
    /// - Dependencies: `scaled`.
    package static func font(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default, scale: CGFloat) -> Font {
        .system(size: scaled(size, scale: scale), weight: weight, design: design)
    }
}

package struct InterfaceFontModifier: ViewModifier {
    @Environment(\.interfaceFontScale) private var scale
    package let size: CGFloat
    package let weight: Font.Weight
    package let design: Font.Design

    package init(size: CGFloat, weight: Font.Weight, design: Font.Design) {
        self.size = size
        self.weight = weight
        self.design = design
    }

    /// - Input: `content`.
    /// - Output: контент с шрифтом.
    /// - What: применяет `InterfaceTypography.font`.
    /// - Dependencies: `InterfaceTypography.font`.
    package func body(content: Content) -> some View {
        content.font(InterfaceTypography.font(size: size, weight: weight, design: design, scale: scale))
    }
}

extension View {
    /// - Input: размер, вес, дизайн.
    /// - Output: вью с модификатором шрифта.
    /// - What: применяет `InterfaceFontModifier`.
    /// - Dependencies: `InterfaceFontModifier`.
    package func interfaceFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(InterfaceFontModifier(size: size, weight: weight, design: design))
    }
}

extension InputLayout {
    /// - Input: масштаб.
    /// - Output: минимальная высота текста.
    /// - What: масштабирует константу `textMinHeight`.
    /// - Dependencies: `InterfaceTypography.scaled`.
    package static func textMinHeight(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(textMinHeight, scale: scale)
    }

    /// - Input: масштаб.
    /// - Output: максимальная высота текста.
    /// - What: масштабирует константу `textMaxHeight`.
    /// - Dependencies: `InterfaceTypography.scaled`.
    package static func textMaxHeight(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(textMaxHeight, scale: scale)
    }

    /// - Input: масштаб.
    /// - Output: вертикальный отступ тулбара.
    /// - What: масштабирует константу.
    /// - Dependencies: `InterfaceTypography.scaled`.
    package static func toolbarVerticalPadding(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(toolbarVerticalPadding, scale: scale)
    }

    /// - Input: масштаб.
    /// - Output: горизонтальный отступ тулбара.
    /// - What: масштабирует константу.
    /// - Dependencies: `InterfaceTypography.scaled`.
    package static func toolbarHorizontalPadding(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(toolbarHorizontalPadding, scale: scale)
    }
}
