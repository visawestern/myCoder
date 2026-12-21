import Foundation

/// Ordinary Stop reaches exactly one mounted environment. The legacy
/// application-wide notification is reserved for the confirmed Quit path.
package enum WindowGenerationStopNotification {
    package static let name = Notification.Name("MiMoWindowStopGeneration")

    /// - Input: the exact environment hosting the selected action.
    /// - Output: one synchronous, window-scoped stop notification.
    /// - What: posts only after the caller's existing action and permission checks.
    /// - Dependencies: NotificationCenter.
    package static func post(to owner: AnyObject, center: NotificationCenter = .default) {
        center.post(name: name, object: owner)
    }

    /// - Input: received notification and the environment owning this panel.
    /// - Output: true for this exact owner or the explicit application-wide quit.
    /// - What: same session identities in different windows are not authority to stop one another.
    /// - Dependencies: NotificationCenter, identity equality.
    package static func reaches(_ notice: Notification, owner: AnyObject) -> Bool {
        if notice.name == .stopGeneration { return notice.object == nil }
        guard notice.name == name, let sender = notice.object as AnyObject? else { return false }
        return sender === owner
    }
}
