import Foundation

/// Единое уведомление «внимание изменилось» (одобрения инструментов и т.п.),
/// чтобы строки сайдбара перечитывали свои «звоночки».
package enum SidebarAttentionNotification {
    package static let changed = Notification.Name("myCoderAttentionChanged")

    /// - Input: нет.
    /// - Output: нет.
    /// - What: рассылает `changed`, чтобы сайдбар пересчитал индикаторы внимания.
    /// - Dependencies: `NotificationCenter.default`, `changed`.
    package static func post() {
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
