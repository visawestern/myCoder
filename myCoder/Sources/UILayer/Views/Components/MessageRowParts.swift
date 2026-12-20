import SwiftUI
package struct RouteChipsView: View {
    package let chips: [String]

    package var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(chips, id: \.self) { chip in
                    Text(RoutedTurnLogic.displayChip(chip))
                        .help(chip)
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.mimo.surface.opacity(0.7))
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke(Color.mimo.border, lineWidth: 0.5)
                        )
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

package struct ColumnResizeHandle: View {
    @Binding package var width: Double
    package var minWidth: Double = 80
    package var maxWidth: Double = 420
    @State private var dragStartWidth: Double?
    @State private var hovering = false

    package var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 9)
            .contentShape(Rectangle())
            .overlay(
                Rectangle()
                    .fill(hovering ? Color.mimo.brand.opacity(0.6) : Color.mimo.border.opacity(0.7))
                    .frame(width: 1)
            )
            .onHover { inside in
                hovering = inside
                if inside {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if dragStartWidth == nil {
                            dragStartWidth = width
                        }
                        width = min(max(dragStartWidth! + value.translation.width, minWidth), maxWidth)
                    }
                    .onEnded { _ in
                        dragStartWidth = nil
                    }
            )
    }
}
