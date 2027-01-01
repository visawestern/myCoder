import Foundation
import Combine


import MyCoderCore
import MyCoderStorage
// MARK: - Notification Model

package struct AppNotification: Identifiable, Equatable, Codable {
    package let id: String
    package let title: String
    package let message: String
    package let type: NotificationType
    package let timestamp: Date
    package var isRead: Bool
    /// First read time. Archival depends on the creation date.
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

    /// - Input: the earlier delivery of the same stable event.
    /// - Output: updated payload with original creation and read state.
    /// - What: keep a repeated event from becoming new or unread again.
    /// - Dependencies: AppNotification.
    fileprivate func retainingState(from earlier: AppNotification) -> AppNotification {
        AppNotification(id: id, title: title, message: message, type: type,
                        timestamp: earlier.timestamp, isRead: earlier.isRead || isRead,
                        readAt: earlier.readAt ?? readAt, action: action)
    }
}

package enum NotificationType: String, Equatable, Codable {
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

package enum NotificationAction: Equatable, Codable {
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
    @Published package private(set) var notifications: [AppNotification] = []
    @Published package private(set) var archivedNotifications: [AppNotification] = []
    private let defaults: UserDefaults?
    private let storageKey = "com.mycoder.notifications.v1"
    private var aging: AnyCancellable?

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: storageKey) {
            do {
                notifications = try JSONDecoder().decode([AppNotification].self, from: data)
                archiveExpired()
            } catch {
                NSLog("Notification history could not be restored: %@", error.localizedDescription)
            }
        }
        aging = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.archiveExpired() }
    }

    package var unreadCount: Int { notifications.filter { !$0.isRead }.count }
    package var sortedNotifications: [AppNotification] {
        notifications.sorted { $0.timestamp > $1.timestamp }
    }

    /// - Input: current time and calendar.
    /// - Output: none.
    /// - What: Move active items to the archive one calendar month after creation.
    /// - Dependencies: Calendar. The partition is also reconstructed on launch.
    package func archiveExpired(now: Date = Date(), calendar: Calendar = .current) {
        let expired = notifications.filter {
            (calendar.date(byAdding: .month, value: 1, to: $0.timestamp) ?? .distantFuture) <= now
        }
        guard !expired.isEmpty else { return }
        let ids = Set(expired.map(\.id))
        notifications.removeAll { ids.contains($0.id) }
        archivedNotifications = (expired + archivedNotifications).sorted { $0.timestamp > $1.timestamp }
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: Store both lists in the application's injected preferences domain.
    /// - Dependencies: UserDefaults and JSONEncoder.
    private func persist() {
        guard let defaults else { return }
        do {
            defaults.set(try JSONEncoder().encode(notifications + archivedNotifications), forKey: storageKey)
        } catch {
            NSLog("Notification history could not be saved: %@", error.localizedDescription)
        }
    }

    /// - Input: notification with a stable event ID.
    /// - Output: none.
    /// - What: Refresh an existing event without restarting its read state or archive lifetime.
    /// - Dependencies: retained event state, archiveExpired and persist.
    package func add(_ notification: AppNotification) {
        if let index = notifications.firstIndex(where: { $0.id == notification.id }) {
            let revised = notification.retainingState(from: notifications[index])
            guard notifications[index] != revised else { return }
            notifications[index] = revised
        } else if let index = archivedNotifications.firstIndex(where: { $0.id == notification.id }) {
            let revised = notification.retainingState(from: archivedNotifications[index])
            guard archivedNotifications[index] != revised else { return }
            archivedNotifications[index] = revised
        } else {
            notifications.insert(notification, at: 0)
        }
        archiveExpired()
        persist()
    }

    /// - Input: notification ID.
    /// - Output: none.
    /// - What: Mark a single notification read.
    /// - Dependencies: markRead.
    package func markAsRead(_ id: String) {
        markRead(id: id)
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: Mark all notifications read in one update per list.
    /// - Dependencies: markRead.
    package func markAllAsRead() {
        archiveExpired()
        markRead(id: nil)
    }

    /// - Input: event ID or nil to include all.
    /// - Output: none.
    /// - What: Stamp the first read without resetting previously read dates.
    /// - Dependencies: Date and persist.
    private func markRead(id: String?) {
        let now = Date()
        let matches: (AppNotification) -> Bool = { !$0.isRead && (id == nil || $0.id == id) }
        let update: (AppNotification) -> AppNotification = { item in
            guard matches(item) else { return item }
            var read = item
            read.isRead = true
            read.readAt = now
            return read
        }
        let active = notifications.contains(where: matches)
        let archived = archivedNotifications.contains(where: matches)
        if active { notifications = notifications.map(update) }
        if archived { archivedNotifications = archivedNotifications.map(update) }
        if active || archived { persist() }
    }

    /// - Input: notification ID.
    /// - Output: none.
    /// - What: Remove a dismissed event from either list.
    /// - Dependencies: persist.
    package func remove(_ id: String) {
        if let index = notifications.firstIndex(where: { $0.id == id }) {
            notifications.remove(at: index)
        } else if let index = archivedNotifications.firstIndex(where: { $0.id == id }) {
            archivedNotifications.remove(at: index)
        } else { return }
        persist()
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: Clear both lists and the saved history.
    /// - Dependencies: UserDefaults.
    package func clearAll() {
        notifications.removeAll()
        archivedNotifications.removeAll()
        defaults?.removeObject(forKey: storageKey)
    }

    // MARK: - Convenience Methods
    
    /// - Input: заголовок, текст, действие.
    /// - Output: нет.
    /// - What: добавляет уведомление типа info.
    /// - Dependencies: `add`, `AppNotification`.
    package func info(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .info, action: action))
    }
    
    /// - Input: заголовок, текст, действие.
    /// - Output: нет.
    /// - What: добавляет уведомление типа success.
    /// - Dependencies: `add`, `AppNotification`.
    package func success(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .success, action: action))
    }
    
    /// - Input: заголовок, текст, действие.
    /// - Output: нет.
    /// - What: добавляет уведомление типа warning.
    /// - Dependencies: `add`, `AppNotification`.
    package func warning(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .warning, action: action))
    }
    
    /// - Input: заголовок, текст, действие.
    /// - Output: нет.
    /// - What: добавляет уведомление типа error.
    /// - Dependencies: `add`, `AppNotification`.
    package func error(title: String, message: String, action: NotificationAction? = nil) {
        add(AppNotification(title: title, message: message, type: .error, action: action))
    }
    
    // MARK: - Task Completion
    
    /// - Input: имя сессии и её id.
    /// - Output: нет.
    /// - What: шлёт success с действием открытия сессии.
    /// - Dependencies: `success`, `L.t`, `AppLocalizationKey`.
    package func taskCompleted(sessionTitle: String, sessionID: String) {
        success(
            title: L.t(AppLocalizationKey.locTaskComplete),
            message: L.t(AppLocalizationKey.locTaskCompleteMessage, sessionTitle),
            action: .openSession(sessionID)
        )
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: шлёт info об остановке ответа.
    /// - Dependencies: `info`, `L.t`.
    package func generationStopped() {
        info(
            title: L.t(AppLocalizationKey.locGenerationStopped),
            message: L.t(AppLocalizationKey.locResponseStopped)
        )
    }
    
    /// - Input: операция и детали.
    /// - Output: нет.
    /// - What: шлёт success с действием открытия git.
    /// - Dependencies: `success`, `L.t`.
    package func gitOperationComplete(operation: String, details: String) {
        success(
            title: L.t(AppLocalizationKey.locGitOperation, operation),
            message: details,
            action: .openGit
        )
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: шлёт warning о потере соединения.
    /// - Dependencies: `warning`, `L.t`.
    package func serverDisconnected() {
        warning(
            title: L.t(AppLocalizationKey.locServerDisconnected),
            message: L.t(AppLocalizationKey.locLocalAgentConnectionLost)
        )
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: шлёт success о подключении.
    /// - Dependencies: `success`, `L.t`.
    package func serverConnected() {
        success(
            title: L.t(AppLocalizationKey.locServerConnected),
            message: L.t(AppLocalizationKey.locConnectedLocalAgent)
        )
    }
    
    /// - Input: нет.
    /// - Output: нет.
    /// - What: шлёт warning о занятой сессии.
    /// - Dependencies: `warning`, `L.t`.
    package func sessionBusy() {
        warning(
            title: L.t(AppLocalizationKey.locSessionBusy),
            message: L.t(AppLocalizationKey.locSessionBusyMessage)
        )
    }
}
