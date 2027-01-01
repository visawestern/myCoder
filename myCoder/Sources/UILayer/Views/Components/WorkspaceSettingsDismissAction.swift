import Foundation

/// The actual Settings backdrop and Escape callbacks share one immutable
/// presentation receipt. A retiring scene cannot dismiss the new scene's overlay.
@MainActor
package struct WorkspaceSettingsDismissAction {
    private let captured: WorkspaceActivePresentationReceipt
    private let current: @MainActor () -> WorkspaceActivePresentationReceipt?
    private let dismiss: @MainActor () -> Void

    /// - Input: original admission receipt, live admission and original dismiss closure.
    /// - Output: a callback owner for the same presented Settings overlay.
    /// - What: keep the two SwiftUI controls on the exact same captured receipt.
    /// - Dependencies: WorkspaceActivePresentationReceipt.
    package init(captured: WorkspaceActivePresentationReceipt,
                 current: @escaping @MainActor () -> WorkspaceActivePresentationReceipt?,
                 dismiss: @escaping @MainActor () -> Void) {
        self.captured = captured
        self.current = current
        self.dismiss = dismiss
    }

    /// - Input: neither a mutable destination nor a replacement owner.
    /// - Output: true exactly when the original receipt still admits dismissal.
    /// - What: run the real dismissal callback only while the captured presentation is current.
    /// - Dependencies: exact receipt equality and the original callback.
    @discardableResult
    package func perform() -> Bool {
        guard current() == captured else { return false }
        dismiss()
        return true
    }
}
