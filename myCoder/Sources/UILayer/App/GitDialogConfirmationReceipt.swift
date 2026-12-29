import Foundation
import MyCoderServices

/// A mounted Git confirmation can only address its exact still-pending request.
/// This value is not authority to run Git or a provider; actions remain caller-owned.
struct GitDialogConfirmationReceipt {
    let action: GitUIAction
    let requestID: UUID?

    /// - Input: the already owner-filtered pending request and live presenting scene.
    /// - Output: true only for this exact action and presentation nonce.
    /// - What: allow the sheet to display without executing or dismissing anything.
    /// - Dependencies: PendingGitPresentation and the existing owner admission.
    func matches(pending: PendingGitPresentation?, sceneIsCurrent: Bool) -> Bool {
        guard sceneIsCurrent, let requestID, let pending else { return false }
        return pending.id == requestID && pending.action == action
    }

    /// - Input: explicit cancellation of this sheet and current pending request.
    /// - Output: whether the caller's dismissal happened; never calls a submit action.
    /// - What: old sheets must not clear a replacement, even for the same Git action.
    /// - Dependencies: matches and the caller's existing dismissal binding.
    @discardableResult
    func dismiss(pending: PendingGitPresentation?, sceneIsCurrent: Bool,
                 clear: () -> Void) -> Bool {
        guard matches(pending: pending, sceneIsCurrent: sceneIsCurrent) else { return false }
        clear()
        return true
    }

    /// - Input: the explicit confirmation callback and currently admitted pending request.
    /// - Output: whether the existing callback was reached.
    /// - What: no accepted callback on construction, presentation, cancellation or stale selection.
    /// - Dependencies: matches and the caller's unchanged post-confirmation owner gate.
    @discardableResult
    func confirm(pending: PendingGitPresentation?, sceneIsCurrent: Bool,
                 submit: () -> Void) -> Bool {
        guard matches(pending: pending, sceneIsCurrent: sceneIsCurrent) else { return false }
        submit()
        return true
    }
}
