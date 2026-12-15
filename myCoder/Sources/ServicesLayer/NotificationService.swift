import Foundation


import MyCoderCore
import MyCoderStorage
// MARK: - Notification Model

package struct AppNotification: Identifiable, Equatable {
    package let id: String
    package let title: String
    package let message: String
    package let type: NotificationType
    package let timestamp: Date
    package var isRead: Bool
    /// When the notification was read. Used to gray it out and to age it out
    /// of the list one hour after reading (user directive 2026-10-29).
    package var readAt: Date?
    package var action: NotificationAction?
    
    package init(
        id: String = UUID().uuidString,
        title: String,
        message: String,
        type: NotificationType = .info,
        timestamp: Date = Date(),
        isRead: Bool = false,
        readAt: Date? = nil,
        action: NotificationAction? = nil
    ) {
        self.id = id
        self.title = title
        self.message = message
        self.type = type
        self.timestamp = timestamp
        self.isRead = isRead
        self.readAt = readAt
        self.action = action
    }
}

package enum NotificationType: String, Equatable {
    case info
    case success
    case warning
    case error
    
    package var icon: String {
        switch self {
        case .info: return "info.circle"
        case .success: return "checkmark.circle"
        case .warning: return "exclamationmark.triangle"
        case .error: return "xmark.circle"
        }
    }
    
    package var color: String {
        switch self {
        case .info: return "brand"
        case .success: return "success"
        case .warning: return "warning"
        case .error: return "error"
        }
    }
}

package enum NotificationAction: Equatable {
    case openSession(String)  // session ID
    /// Opens a chat and scrolls to one concrete message, so tapping a
    /// tool-approval alert lands on the card that raised it instead of only
    /// opening the chat at the newest message.
    case openMessage(sessionID: String, messageID: String)
    case openSettings
    case openGit
    case custom(String)       // URL or action identifier
}


// MARK: - Notification Service

/// UI-facing notification list. `@Published` is not thread-safe, so the
/// whole service is main-actor isolated: every mutation happens on the main
/// thread and the compiler rejects background calls. A test that mutated it
/// from `DispatchQueue.global()` crashed the full suite with SIGSEGV
/// (2026-11-11); that race was the test's, not the model's.
@MainActor
package final class NotificationService: ObservableObject {
    @Published package var notifications: [AppNotification] = []
    @Published package private(set) var unreadCount: Int = 0
    
    private let maxNotifications = 50
    private var pruneTimer: Timer?
    /// Read notifications live for one hour, then drop out of the list.
    package nonisolated static let readLifetime: TimeInterval = 3600
    
    package init() {
        startPruneTimer()
    }
    
    package var sortedNotifications: [AppNotification] {
        pruneExpiredRead()
        return notifications.sorted { $0.timestamp > $1.timestamp }
    }
    
    /// Drop read notifications whose reading happened earlier than `readLifetime`
    /// before `now`. Unread notifications stay regardless of age.
    package static func pruneItems(
        _ items: [AppNotification],
        now: Date = Date(),
        readLifetime: TimeInterval = readLifetime
    ) -> [AppNotification] {
        items.filter { item in
            guard item.isRead, let readAt = item.readAt else { return true }
            return now.timeIntervalSince(readAt) < readLifetime
        }
    }
    
    package func add(_ notification: AppNotification) {
        notifications.insert(notification, at: 0)
        if !notification.isRead {
            unreadCount += 1
        }
        // Enforce max limit
        if notifications.count > maxNotifications {
            notifications = Array(notifications.prefix(maxNotifications))
        }
    }
    
    package func markAsRead(_ id: String) {
        guard let index = notifications.firstIndex(where: { $0.id == id }),
              !notifications[index].isRead else { return }
        notifications[index].isRead = true
        notifications[index].readAt = Date()
        unreadCount = max(0, unreadCount - 1)
    }
    
    private func pruneExpiredRead() {
        let before = notifications.count
        notifications = Self.pruneItems(notifications)
        if notifications.count != before {
            objectWillChange.send()
        }
    }
    
    private func startPruneTimer() {
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            // The timer is scheduled from a main-actor init on the main run
            // loop, but the closure itself is nonisolated; hop explicitly.
            Task { @MainActor in
                self?.pruneExpiredRead()
            }
        }
    }
    
    package func markAllAsRead() {
        for index in notifications.indices {
            notifications[index].isRead = true
        }
        unreadCount = 0
    }
    
    package func remove(_ id: String) {
        if let index = notifications.firstIndex(where: { $0.id == id }) {
            if !notifications[index].isRead {
                unreadCount = max(0, unreadCount - 1)
            }
            notifications.remove(at: index)
        }
    }
    
    package func clearAll() {
        notifications.removeAll()
        unreadCount = 0
    }
    
    // MARK: - Convenience Methods
    
    package func info(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .info, action: action))
    }
    
    package func success(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .success, action: action))
    }
    
    package func warning(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .warning, action: action))
    }
    
    package func error(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .error, action: action))
    }
    
    // MARK: - Task Completion
    
    package func taskCompleted(sessionTitle: String, sessionID: String) {
        success(
            title: L.t(AppLocalizationKey.locTaskComplete),
            message: L.t(AppLocalizationKey.locTaskCompleteMessage, sessionTitle),
            action: .openSession(sessionID)
        )
    }
    
    package func generationStopped() {
        info(
            title: L.t(AppLocalizationKey.locGenerationStopped),
            message: L.t(AppLocalizationKey.locResponseStopped)
        )
    }
    
    package func gitOperationComplete(operation: String, details: String) {
        success(
            title: L.t(AppLocalizationKey.locGitOperation, operation),
            message: details,
            action: .openGit
        )
    }
    
    package func serverDisconnected() {
        warning(
            title: L.t(AppLocalizationKey.locServerDisconnected),
            message: L.t(AppLocalizationKey.locLocalAgentConnectionLost)
        )
    }
    
    package func serverConnected() {
        success(
            title: L.t(AppLocalizationKey.locServerConnected),
            message: L.t(AppLocalizationKey.locConnectedLocalAgent)
        )
    }
    
    package func sessionBusy() {
        warning(
            title: L.t(AppLocalizationKey.locSessionBusy),
            message: L.t(AppLocalizationKey.locSessionBusyMessage)
        )
    }
}
