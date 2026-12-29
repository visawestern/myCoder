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
    let onConfirmed: @MainActor (ProjectNamespaceTransfer.DeletionTarget) -> Void
    private let onDecision: (@MainActor (ProjectDeletionAdmission.Decision) -> Void)?

    init(presentation: ProjectDeletionAdmission.Presentation, language: AppLanguage,
         admission: Binding<ProjectDeletionAdmission>,
         onConfirmed: @escaping @MainActor (ProjectNamespaceTransfer.DeletionTarget) -> Void,
         onDecision: (@MainActor (ProjectDeletionAdmission.Decision) -> Void)? = nil) {
        precondition(onDecision == nil || TestRunDetector.isRunningTests)
        self.presentation = presentation
        self.language = language
        self.admission = admission
        self.onConfirmed = onConfirmed
        self.onDecision = onDecision
    }

    /// - Input: The explicit interface language of this alert.
    /// - Output: Localized title describing removal from myCoder.
    /// - What: Use the same title in the alert and both project trash tooltips.
    /// - Dependencies: LocalizationRuntime.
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
        admission: Binding<ProjectDeletionAdmission>,
        onDecision: (@MainActor (ProjectDeletionAdmission.Decision) -> Void)? = nil
    ) -> Binding<Bool> {
        precondition(onDecision == nil || TestRunDetector.isRunningTests)
        return Binding(
            get: { presentation.map { admission.wrappedValue.isCurrent($0) } ?? false },
            set: { presented in
                guard !presented, let presentation else { return }
                _ = resolve(presentation, decision: .dismiss, admission: admission, onDecision: onDecision)
            }
        )
    }

    /// - Input: The decision made using this presentation's own native button.
    /// - Output: No value; confirmation may dispatch the captured target once.
    /// - What: Reject stale callbacks and never authorize No or dismissal.
    /// - Dependencies: ProjectDeletionAdmission, resolve.
    private func choose(_ decision: ProjectDeletionAdmission.Decision) {
        if let target = Self.resolve(presentation, decision: decision, admission: admission, onDecision: onDecision) {
            onConfirmed(target)
        }
    }

    /// - Input: Exact captured presentation, decision, admission binding and optional test receipt.
    /// - Output: The immutable authorized target only for its current Yes.
    /// - What: Consume one current presentation; leave a successor untouched.
    /// - Dependencies: ProjectDeletionAdmission.resolve.
    private static func resolve(
        _ presentation: ProjectDeletionAdmission.Presentation,
        decision: ProjectDeletionAdmission.Decision,
        admission: Binding<ProjectDeletionAdmission>,
        onDecision: (@MainActor (ProjectDeletionAdmission.Decision) -> Void)?
    ) -> ProjectNamespaceTransfer.DeletionTarget? {
        var value = admission.wrappedValue
        guard value.isCurrent(presentation) else { return nil }
        let target = value.resolve(presentation, decision: decision)
        admission.wrappedValue = value
        onDecision?(decision)
        return target
    }
}

extension View {
    /// - Input: Exact pending project presentation, UI locale and admission binding.
    /// - Output: The real SwiftUI system alert used by the settings page.
    /// - What: One implementation for native presentation and both concrete buttons.
    /// - Dependencies: ProjectDeletionAlertControls, SwiftUI alert.
    @MainActor
    func projectDeletionAlert(
        presentation: ProjectDeletionAdmission.Presentation?, language: AppLanguage,
        admission: Binding<ProjectDeletionAdmission>,
        onConfirmed: @escaping @MainActor (ProjectNamespaceTransfer.DeletionTarget) -> Void,
        onDecision: (@MainActor (ProjectDeletionAdmission.Decision) -> Void)? = nil
    ) -> some View {
        alert(
            ProjectDeletionAlertControls.title(language: language),
            isPresented: ProjectDeletionAlertControls.isPresented(
                presentation, admission: admission, onDecision: onDecision
            ),
            presenting: presentation
        ) { presented in
            let controls = ProjectDeletionAlertControls(
                presentation: presented, language: language, admission: admission,
                onConfirmed: onConfirmed, onDecision: onDecision
            )
            controls.noButton()
            controls.yesButton()
        } message: { presented in
            ProjectDeletionAlertControls(
                presentation: presented, language: language, admission: admission,
                onConfirmed: onConfirmed, onDecision: onDecision
            ).messageText
        }
    }
}
