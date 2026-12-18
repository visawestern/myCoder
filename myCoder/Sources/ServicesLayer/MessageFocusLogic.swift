import Foundation

import MyCoderCore
import MyCoderStorage
/// One-shot request to bring a concrete message into view. Created when the
/// user taps a tool-approval notification; carrying the message id is what
/// makes the tap land on the card that raised the alert instead of only
/// opening the chat at its newest message.
package struct MessageFocusRequest: Equatable, Identifiable {
    package let sessionID: String
    package let messageID: String
    /// A fresh token per request, so tapping the same notification twice
    /// re-triggers the scroll even though session and message are unchanged.
    package let token: UUID

    package var id: UUID { token }

    package init(sessionID: String, messageID: String, token: UUID = UUID()) {
        self.sessionID = sessionID
        self.messageID = messageID
        self.token = token
    }
}

/// Pure rules for applying a focus request to the currently loaded history.
package enum MessageFocusLogic {
    package static let maxOlderPageLoads = 20

    /// - Input: запрос фокуса и id сессии.
    /// - Output: true, если запрос относится к этой сессии.
    /// - What: сравнивает id, nil-safe.
    /// - Dependencies: `MessageFocusRequest`.
    package static func applies(_ request: MessageFocusRequest?, to sessionID: String?) -> Bool {
        guard let request, let sessionID else { return false }
        return request.sessionID == sessionID
    }

    /// - Input: id сообщения и список сообщений.
    /// - Output: true, если сообщение уже загружено.
    /// - What: поиск по id.
    /// - Dependencies: `Message`.
    package static func isLoaded(messageID: String, in messages: [Message]) -> Bool {
        messages.contains { $0.id == messageID }
    }

    /// Older pages are only worth loading while the target is still missing
    /// and the store says there is more history to fetch.
    /// - Input: `messageID` — String, `messages` — [Message], `hasMoreMessages` — Bool, `attempts` — Int
    /// - Output: Bool
    /// - What: Older pages are only worth loading while the target is still missing and the store says there is more history to fetch.
    /// - Dependencies: `Message`
    package static func shouldLoadOlderPage(
        messageID: String,
        messages: [Message],
        hasMoreMessages: Bool,
        attempts: Int
    ) -> Bool {
        guard !isLoaded(messageID: messageID, in: messages) else { return false }
        guard hasMoreMessages else { return false }
        return attempts < maxOlderPageLoads
    }
}
