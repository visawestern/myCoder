import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Observes the actual existing Admin metadata button without invoking a
/// system sheet on the user's desktop. Explicit fixture color bypasses the
/// process-wide appearance preference while mounting this control offscreen.
@MainActor
struct ProjectRemoteTargetAdminLauncherFixture {
    let iconColor: Color
    let capture: @MainActor (Bool, PrimitiveButtonStyleConfiguration) -> Void

    init(iconColor: Color, capture: @escaping @MainActor (Bool, PrimitiveButtonStyleConfiguration) -> Void) {
        precondition(TestRunDetector.isRunningTests)
        self.iconColor = iconColor
        self.capture = capture
    }
}

/// The actual active Admin row's remote metadata control. Its selection is
/// the same binding used by StorageSettingsView's production sheet modifier.
@MainActor
struct ProjectRemoteTargetAdminLauncher: View {
    let row: WindowProjectRemoteTargetSettingsRow
    private let database: @MainActor () -> DatabaseBridge
    private let language: @MainActor () -> AppLanguage
    @Binding private var deletionInProgress: Bool
    @Binding private var editor: ProjectRemoteTargetEditorSession?
    private let fixture: ProjectRemoteTargetAdminLauncherFixture?

    init(row: WindowProjectRemoteTargetSettingsRow,
         database: @escaping @MainActor () -> DatabaseBridge,
         language: @escaping @MainActor () -> AppLanguage,
         deletionInProgress: Binding<Bool>, editor: Binding<ProjectRemoteTargetEditorSession?>,
         fixture: ProjectRemoteTargetAdminLauncherFixture? = nil) {
        self.row = row
        self.database = database
        self.language = language
        _deletionInProgress = deletionInProgress
        _editor = editor
        self.fixture = fixture
    }

    var body: some View {
        let label = ProjectRemoteTargetEditorLabels.localized(language()).title
        let control = Button(action: open) {
            Image(systemName: "server.rack")
                .interfaceFont(size: 11)
                .foregroundColor(fixture?.iconColor ?? Color.mimo.brand)
        }
        .disabled(row.entry.isArchived || deletionInProgress)
        .help(label)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier("project-admin.remote-targets")
        if let fixture {
            control.buttonStyle(ProjectRemoteTargetEditorCaptureStyle(capture: fixture.capture))
        } else {
            control.buttonStyle(HandCursorButtonStyle())
        }
    }

    /// - Input: original displayed active project row and actual mounted editor binding.
    /// - Output: the exact row's passive session (or safe unavailable state).
    /// - What: current deletion and bridge admission are rechecked at the real button action.
    /// - Dependencies: original immutable row selection and owning window callbacks.
    private func open() {
        guard !row.entry.isArchived, !deletionInProgress, editor == nil else { return }
        editor = .init(row: row, database: database(), language: language())
    }
}
