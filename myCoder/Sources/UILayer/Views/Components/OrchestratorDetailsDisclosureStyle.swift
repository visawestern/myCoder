import SwiftUI

/// Retains the compact disclosure caption, leading chevron and indented
/// explanation. Both ordinary rendering and the mounted fixture use the
/// real DisclosureGroup binding and this same actual Button action.
@MainActor
struct OrchestratorDetailsDisclosureStyle: DisclosureGroupStyle {
    let controlID: String
    let port: MountedControlReceiptPort?

    /// - Input: the actual disclosure configuration.
    /// - Output: its existing label, real toggle control and conditional details.
    /// - What: preserve native SwiftUI expansion state and optionally observe its real button.
    /// - Dependencies: DisclosureGroupStyle and MountedControlReceiptPort.
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .interfaceFont(size: 9, weight: .semibold)
                        .foregroundColor(Color.mimo.textMuted)
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    configuration.label
                }
                .contentShape(Rectangle())
            }
            .modifier(OrchestratorDetailsButtonStyle(controlID: controlID, port: port))
            if configuration.isExpanded {
                configuration.content.padding(.leading, 15)
            }
        }
    }
}

@MainActor
private struct OrchestratorDetailsButtonStyle: ViewModifier {
    let controlID: String
    let port: MountedControlReceiptPort?

    /// - Input: same real disclosure Button.
    /// - Output: plain compact normal look or an explicit mounted observation.
    /// - What: no alternate action or state is constructed for fixtures.
    /// - Dependencies: MountedControlReceiptPort and PlainButtonStyle.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let port {
            content.mountedControlButtonStyle(controlID, port: port)
        } else {
            content.buttonStyle(PlainButtonStyle())
        }
    }
}
