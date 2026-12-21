import Foundation

/// The output-limit card can open settings only for its own window and selection.
package struct ModelParametersOpenScope: Equatable, Sendable {
    private let windowID: UUID
    private let sessionID: String?
    private let selectionEpoch: UInt64
    private let modelID: String

    /// - Input: the mounted window, selected chat and visit, and parameter store model ID.
    /// - Output: an exact presentation scope or nil.
    /// - What: no unmounted window or absent model can request a popover.
    /// - Dependencies: UUID.
    package init?(windowID: UUID?, sessionID: String?, selectionEpoch: UInt64, modelID: String?) {
        guard let windowID, let modelID, !modelID.isEmpty else { return nil }
        self.windowID = windowID
        self.sessionID = sessionID
        self.selectionEpoch = selectionEpoch
        self.modelID = modelID
    }

    /// - Input: none.
    /// - Output: a scoped presentation request.
    /// - What: carries an immutable origin without a fallback to the currently focused window.
    /// - Dependencies: Notification.
    package func request() -> Notification {
        Notification(name: .openModelParameters, userInfo: ["modelParametersScope": self])
    }

    /// - Input: a presentation request and this receiving scope.
    /// - Output: true only when the original window, chat, and model still match.
    /// - What: rejects global notifications and selection changes before the popover opens.
    /// - Dependencies: Notification, modelParametersScope.
    package func matches(_ notice: Notification) -> Bool {
        notice.name == .openModelParameters && (notice.userInfo?["modelParametersScope"] as? Self) == self
    }
}

extension Notification.Name {
    package static let openModelParameters = Notification.Name("myCoder.openModelParameters")
}
