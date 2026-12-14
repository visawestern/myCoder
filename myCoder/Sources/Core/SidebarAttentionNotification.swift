import Foundation

/// Единое уведомление «внимание изменилось» (одобрения инструментов и т.п.),
/// чтобы строки сайдбара перечитывали свои «звоночки».
package enum SidebarAttentionNotification {
    package static let changed = Notification.Name("myCoderAttentionChanged")

    package static func post() {
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
