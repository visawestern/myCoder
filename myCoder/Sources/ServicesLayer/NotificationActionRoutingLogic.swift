import Foundation

import MyCoderCore
import MyCoderStorage
package enum NotificationActionRoutingLogic {
    package static let shouldMarkReadBeforeRouting = true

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
