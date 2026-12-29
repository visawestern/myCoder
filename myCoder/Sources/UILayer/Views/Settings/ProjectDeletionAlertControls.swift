import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// The same concrete buttons and immutable admission binding used by the
/// system alert. A standalone fixture can mount them without any AppState.
@MainActor
struct ProjectDeletionAlertControls {
    let presentation: ProjectDeletionAdmission.Presentation
    let language: AppLanguage
    let admission: Binding<ProjectDeletionAdmission>
    let onConfirmed: (ProjectNamespaceTransfer.DeletionTarget) -> Void

    static func title(language: AppLanguage) -> String {
        LocalizationRuntime.t(AppLocalizationKey.locAlertDeleteProject.rawValue, language: language)
    }

    var noTitle: String {
        LocalizationRuntime.t(AppLocalizationKey.locNo.rawValue, language: language)
    }

    var yesTitle: String {
        LocalizationRuntime.t(AppLocalizationKey.locYes.rawValue, language: language)
    }

    var message: String {
        ProjectDeleteConfirmation.deletionDescription(projectPath: presentation.target.path, language: language)
    }

    var messageText: Text { Text(verbatim: message) }

    /// - Input: Immutable presentation, admission binding and explicit locale.
    /// - Output: Concrete cancel button for SwiftUI's alert action builder.
    /// - What: Reject its exact presentation; never dispatch storage.
    /// - Dependencies: SwiftUI Button, ProjectDeletionAdmission.
    func noButton() -> Button<Text> {
        Button(role: .cancel, action: { choose(.no) }) { Text(verbatim: noTitle) }
    }

    /// - Input: Immutable presentation, admission binding and explicit locale.
    /// - Output: Concrete destructive confirmation button for the system alert.
    /// - What: Dispatch only the outstanding presentation's own confirmed target.
    /// - Dependencies: SwiftUI Button, ProjectDeletionAdmission.
    func yesButton() -> Button<Text> {
        Button(role: .destructive, action: { choose(.yes) }) { Text(verbatim: yesTitle) }
    }

    /// - Input: The presentation captured by the alert's binding, if any.
    /// - Output: A presentation binding that cannot dismiss a successor.
    /// - What: Treat a binding dismissal as a refusal of that exact presentation.
    /// - Dependencies: SwiftUI Binding, ProjectDeletionAdmission.
    static func isPresented(
        _ presentation: ProjectDeletionAdmission.Presentation?,
        admission: Binding<ProjectDeletionAdmission>
    ) -> Binding<Bool> {
        Binding(
            get: { presentation.map { admission.wrappedValue.isCurrent($0) } ?? false },
            set: { presented in
                guard !presented, let presentation else { return }
                _ = resolve(presentation, decision: .dismiss, admission: admission)
            }
        )
    }

    private func choose(_ decision: ProjectDeletionAdmission.Decision) {
        if let target = Self.resolve(presentation, decision: decision, admission: admission) {
            onConfirmed(target)
        }
    }

    private static func resolve(
        _ presentation: ProjectDeletionAdmission.Presentation,
        decision: ProjectDeletionAdmission.Decision,
        admission: Binding<ProjectDeletionAdmission>
    ) -> ProjectNamespaceTransfer.DeletionTarget? {
        var value = admission.wrappedValue
        guard value.isCurrent(presentation) else { return nil }
        let target = value.resolve(presentation, decision: decision)
        admission.wrappedValue = value
        return target
    }
}
