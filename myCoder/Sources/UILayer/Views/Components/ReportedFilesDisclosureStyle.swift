import SwiftUI
import MyCoderCore

/// Observes the actual reported-file controls and row lifetime only in an
/// explicitly supplied test. The ordinary report uses exactly the same
/// disclosure button, label, binding and expanded content.
package enum TurnArtifactsMountComponent: Hashable {
    case notice(String)
    case row(String)
    case unavailable(path: String, title: String)
    case action(path: String, title: String)
}

@MainActor
package struct TurnArtifactsMountFixture {
    let header: @MainActor (UUID, PrimitiveButtonStyleConfiguration?, Int, Bool) -> Void
    let presence: @MainActor (UUID, TurnArtifactsMountComponent, Bool) -> Void

    package init(header: @escaping @MainActor (UUID, PrimitiveButtonStyleConfiguration?, Int, Bool) -> Void,
                 presence: @escaping @MainActor (UUID, TurnArtifactsMountComponent, Bool) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.header = header
        self.presence = presence
    }
}

/// The reported files retain a compact leading chevron, the existing
/// caption/count and an indented list. SwiftUI still owns the same
/// DisclosureGroup expansion binding; both production and test use this
/// actual Button action and the same expanded content.
@MainActor
struct ReportedFilesDisclosureStyle: DisclosureGroupStyle {
    let count: Int
    let fixture: TurnArtifactsMountFixture?

    /// - Input: actual SwiftUI control configuration.
    /// - Output: the actual disclosure or control label content.
    /// - What: preserve the real action and optionally expose its mounted witness.
    /// - Dependencies: SwiftUI and the explicit fixture.
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .interfaceFont(size: 9, weight: .semibold)
                        .foregroundColor(Color.mimo.textSecondary)
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    configuration.label
                }
                .contentShape(Rectangle())
            }
            .modifier(ReportedFilesHeaderButtonStyle(count: count, expanded: configuration.isExpanded, fixture: fixture))
            if configuration.isExpanded {
                configuration.content.padding(.leading, 15)
            }
        }
    }
}

@MainActor
private struct ReportedFilesHeaderButtonStyle: ViewModifier {
    let count: Int
    let expanded: Bool
    let fixture: TurnArtifactsMountFixture?

    /// - Input: existing production content or control.
    /// - Output: unchanged content/style or the explicit mounted witness.
    /// - What: never invoke a file action or construct alternate disclosure state.
    /// - Dependencies: SwiftUI and TurnArtifactsMountFixture.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let fixture {
            content.buttonStyle(ReportedFilesHeaderCaptureStyle(count: count, expanded: expanded, fixture: fixture))
        } else {
            content.buttonStyle(PlainButtonStyle())
        }
    }
}

@MainActor
private struct ReportedFilesHeaderCaptureStyle: PrimitiveButtonStyle {
    let count: Int
    let expanded: Bool
    let fixture: TurnArtifactsMountFixture

    /// - Input: actual SwiftUI control configuration.
    /// - Output: the actual disclosure or control label content.
    /// - What: preserve the real action and optionally expose its mounted witness.
    /// - Dependencies: SwiftUI and the explicit fixture.
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration, count: count, expanded: expanded, fixture: fixture)
    }

    private struct Label: View {
        let configuration: PrimitiveButtonStyleConfiguration
        let count: Int
        let expanded: Bool
        let fixture: TurnArtifactsMountFixture
        @State private var id = UUID()

        var body: some View {
            configuration.label
                .onAppear { fixture.header(id, configuration, count, expanded) }
                .onChange(of: expanded) { _, value in fixture.header(id, configuration, count, value) }
                .onChange(of: count) { _, value in fixture.header(id, configuration, value, expanded) }
                .onDisappear { fixture.header(id, nil, count, expanded) }
        }
    }
}

/// Report actual label/row mounts instead of a separate availability model.
/// The default path does not observe, trigger or change any view.
@MainActor
struct ReportedFileMountWitness: ViewModifier {
    let fixture: TurnArtifactsMountFixture?
    let component: TurnArtifactsMountComponent
    @State private var id = UUID()

    /// - Input: existing production content or control.
    /// - Output: unchanged content/style or the explicit mounted witness.
    /// - What: never invoke a file action or construct alternate disclosure state.
    /// - Dependencies: SwiftUI and TurnArtifactsMountFixture.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let fixture {
            content
                .onAppear { fixture.presence(id, component, true) }
                .onDisappear { fixture.presence(id, component, false) }
        } else {
            content
        }
    }
}

/// Keep the established hand-cursor style outside the isolated fixture.
/// The observed configuration is the actual action Button's label; tests
/// never invoke Finder, an external app, a browser or a save panel.
@MainActor
struct ReportedFileActionButtonStyle: ViewModifier {
    let fixture: TurnArtifactsMountFixture?
    let component: TurnArtifactsMountComponent

    /// - Input: existing production content or control.
    /// - Output: unchanged content/style or the explicit mounted witness.
    /// - What: never invoke a file action or construct alternate disclosure state.
    /// - Dependencies: SwiftUI and TurnArtifactsMountFixture.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let fixture {
            content.buttonStyle(ReportedFileActionCaptureStyle(fixture: fixture, component: component))
        } else {
            content.buttonStyle(HandCursorButtonStyle())
        }
    }
}

@MainActor
private struct ReportedFileActionCaptureStyle: PrimitiveButtonStyle {
    let fixture: TurnArtifactsMountFixture
    let component: TurnArtifactsMountComponent

    /// - Input: actual SwiftUI control configuration.
    /// - Output: the actual disclosure or control label content.
    /// - What: preserve the real action and optionally expose its mounted witness.
    /// - Dependencies: SwiftUI and the explicit fixture.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(ReportedFileMountWitness(fixture: fixture, component: component))
    }
}
