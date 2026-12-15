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
    package static func scaled(_ base: CGFloat, scale: CGFloat) -> CGFloat {
        (base * scale).rounded(.toNearestOrAwayFromZero)
    }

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

    package func body(content: Content) -> some View {
        content.font(InterfaceTypography.font(size: size, weight: weight, design: design, scale: scale))
    }
}

extension View {
    package func interfaceFont(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(InterfaceFontModifier(size: size, weight: weight, design: design))
    }
}

extension InputLayout {
    package static func textMinHeight(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(textMinHeight, scale: scale)
    }

    package static func textMaxHeight(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(textMaxHeight, scale: scale)
    }

    package static func toolbarVerticalPadding(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(toolbarVerticalPadding, scale: scale)
    }

    package static func toolbarHorizontalPadding(scale: CGFloat) -> CGFloat {
        InterfaceTypography.scaled(toolbarHorizontalPadding, scale: scale)
    }
}
