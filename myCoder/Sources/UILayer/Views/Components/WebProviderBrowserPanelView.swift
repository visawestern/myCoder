import SwiftUI

/// The interactive browser replaces the chat until dismissed. The sidebar
/// keeps the same cast alive independently of panel visibility.
package struct WebProviderBrowserPanel<Content: View>: View {
    package let config: WebBrowserPanelConfig
    package let onHide: () -> Void
    @ViewBuilder package let content: (CGSize) -> Content

    package var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "globe")
                    .foregroundColor(Color.mimo.cyan)
                Text(config.providerName)
                    .interfaceFont(size: 12, weight: .semibold)
                    .lineLimit(1)
                Text("· \(chatLabel)")
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(action: onHide) {
                    Image(systemName: "xmark")
                        .interfaceFont(size: 11, weight: .medium)
                }
                .buttonStyle(HandCursorButtonStyle())
                .foregroundColor(Color.mimo.textMuted)
                .help(L.t("Hide the browser panel (the page stays alive)"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.mimo.border.opacity(0.6))

            GeometryReader { geo in
                content(geo.size)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.mimo.background)
            .clipShape(RoundedCorners(radius: 4))

        }
        .background(Color.mimo.border.opacity(0.3))
        .clipShape(RoundedCorners(radius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.mimo.border, lineWidth: 1)
        )
    }

    private var chatLabel: String {
        config.chatID == "provider-default" ? "new chat" : String(config.chatID.prefix(8))
    }
}

/// Simple corner clipping (top corners only) used by the panel.
package struct RoundedCorners: Shape {
    package var radius: CGFloat

    package init(radius: CGFloat) {
        self.radius = radius
    }

    /// - Input: `rect` — доступная область.
    /// - Output: путь панели со скруглёнными углами.
    /// - What: строит контур с радиусом, ограниченным половиной сторон.
    /// - Dependencies: `radius`, SwiftUI `Path`.
    package func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(radius, rect.width / 2, rect.height / 2)
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r),
                    radius: r,
                    startAngle: .degrees(180),
                    endAngle: .degrees(270),
                    clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
                    radius: r,
                    startAngle: .degrees(270),
                    endAngle: .degrees(0),
                    clockwise: false)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
