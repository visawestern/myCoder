import Foundation

import MyCoderCore
import MyCoderStorage
package enum NotificationActionRoutingLogic {
    package static let shouldMarkReadBeforeRouting = true

    /// - Input: `action` — действие уведомления; `sessionWasFound` — нашлась ли сессия.
    /// - Output: true, если открытый sheet нужно закрыть.
    /// - What: настройки и git закрывают sheet всегда, сессия/сообщение — только при успехе.
    /// - Dependencies: `NotificationAction`.
    package static func shouldDismissSheet(
        after action: NotificationAction,
        sessionWasFound: Bool
    ) -> Bool {
        switch action {
        case .openSession, .openMessage:
            return sessionWasFound
        case .openSettings, .openGit:
            return true
        case .custom:
            return false
        }
    }
}
