import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Старение уведомлений")
struct NotificationAgingTests {

    private func notification(isRead: Bool, readAt: Date? = nil, createdAt: Date = Date()) -> AppNotification {
        AppNotification(
            title: "t",
            message: "m",
            timestamp: createdAt,
            isRead: isRead,
            readAt: readAt
        )
    }

    @Test("Archive at one calendar month, including unread items")
    func archiveBoundary() throws {
        let now = Date()
        let deadline = try #require(Calendar.current.date(byAdding: .month, value: 1, to: now))
        let service = NotificationService()
        service.add(notification(isRead: true, readAt: now, createdAt: now))
        service.add(notification(isRead: false, createdAt: now))
        service.archiveExpired(now: deadline.addingTimeInterval(-1))
        #expect(service.notifications.count == 2)
        #expect(service.unreadCount == 1)
        service.archiveExpired(now: deadline)
        #expect(service.notifications.isEmpty)
        #expect(service.unreadCount == 0)
        #expect(service.archivedNotifications.count == 2)
    }

    @Test("Badge and archive survive reopening")
    func reload() throws {
        let suite = "com.mycoder.tests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = NotificationService(defaults: defaults)
        service.add(notification(isRead: false, createdAt: Date().addingTimeInterval(-35 * 86400)))
        service.add(notification(isRead: false))
        service.markAllAsRead()
        let restored = NotificationService(defaults: defaults)
        #expect(restored.notifications.count == 1)
        #expect(restored.unreadCount == 0)
        #expect(restored.archivedNotifications.first?.isRead == true)
    }

    @Test("markAsRead фиксирует время прочтения")
    func markAsReadStampsReadAt() {
        let service = NotificationService()
        let note = notification(isRead: false)
        service.add(note)
        let id = note.id
        service.markAsRead(id)
        #expect(service.notifications.first?.isRead == true)
        #expect(service.notifications.first?.readAt != nil)
    }
}
