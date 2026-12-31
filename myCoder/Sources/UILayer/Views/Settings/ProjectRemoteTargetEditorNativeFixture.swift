import SwiftUI
import MyCoderCore

struct ProjectRemoteTargetEditorPalette {
    let surface: Color
    let textSecondary: Color
    let textMuted: Color
    let warning: Color
    let error: Color

    static var current: Self {
        .init(surface: Color.mimo.surface, textSecondary: Color.mimo.textSecondary,
              textMuted: Color.mimo.textMuted, warning: Color.mimo.warning, error: Color.mimo.error)
    }
}

/// Offscreen-only observation of the actual existing metadata editor buttons.
/// The synthetic palette avoids touching user appearance preferences.
@MainActor
struct ProjectRemoteTargetEditorNativeFixture {
    enum Control: Hashable {
        case add, save(UUID), edit(UUID, UInt64), remove(UUID, UInt64), confirmRemove(UUID, UUID)
    }

    let palette: ProjectRemoteTargetEditorPalette
    let capture: @MainActor (Control, Bool, PrimitiveButtonStyleConfiguration) -> Void

    init(palette: ProjectRemoteTargetEditorPalette,
         capture: @escaping @MainActor (Control, Bool, PrimitiveButtonStyleConfiguration) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.palette = palette
        self.capture = capture
    }
}

@MainActor
struct ProjectRemoteTargetEditorCaptureStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let capture: @MainActor (Bool, PrimitiveButtonStyleConfiguration) -> Void

    /// - Input: actual native production button configuration and enabled state.
    /// - Output: same label with synthetic observation, not an alternative action.
    /// - What: tests invoke the real trigger only when its existing control is enabled.
    /// - Dependencies: SwiftUI primitive style.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onAppear { capture(enabled, configuration) }
            .onChange(of: enabled) { _, value in capture(value, configuration) }
    }
}
