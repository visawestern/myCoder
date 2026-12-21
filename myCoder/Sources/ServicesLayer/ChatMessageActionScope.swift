import Foundation

/// A visible row command belongs to one mounted window and one chat, even
/// when windows share the same database, AppState, or message IDs.
package struct ChatMessageActionScope: Equatable, Sendable {
    private let windowID: UUID
    private let sessionID: String

    /// - Input: the content window token and its visible session.
    /// - Output: an exact scope, or nil when there is no owner.
    /// - What: provides no fallback to the current global window.
    /// - Dependencies: UUID.
    package init?(windowID: UUID?, sessionID: String?) {
        guard let windowID, let sessionID, !sessionID.isEmpty else { return nil }
        self.windowID = windowID
        self.sessionID = sessionID
    }

    /// - Input: an existing row action and a message ID.
    /// - Output: a scope-tagged notification for a visible row command.
    /// - What: an unrecognized action or an empty ID cannot be delivered.
    /// - Dependencies: Notification.
    package func request(_ name: Notification.Name, messageID: String) -> Notification? {
        guard [.editMessage, .resendMessage, .retryMessage, .visibleChatRollbackRequested].contains(name),
              !messageID.isEmpty else { return nil }
        return Notification(name: name, userInfo: ["messageActionScope": self, "messageId": messageID])
    }

    /// - Input: notification and the existing action its listener accepts.
    /// - Output: the exact visible message ID or nil for unscoped, stale or foreign commands.
    /// - What: compares both window and session before routing a row action.
    /// - Dependencies: Notification, ChatMessageActionScope.
    package func messageID(in note: Notification, expecting action: Notification.Name) -> String? {
        guard note.name == action, (note.userInfo?["messageActionScope"] as? Self) == self,
              let messageID = note.userInfo?["messageId"] as? String, !messageID.isEmpty else { return nil }
        return messageID
    }

    /// - Input: a visible-row rollback notification.
    /// - Output: the captured message and session, only for the originating window.
    /// - What: resolves the visible action without trusting a separate chatId or current focus.
    /// - Dependencies: messageID(in:expecting:).
    package func visibleRollbackTarget(in note: Notification) -> (messageID: String, sessionID: String)? {
        guard let message = messageID(in: note, expecting: .visibleChatRollbackRequested) else { return nil }
        return (message, sessionID)
    }
}

extension Notification.Name {
    /// Visible chat row only. The separate existing API request may target an unopened chat.
    package static let visibleChatRollbackRequested = Notification.Name("myCoder.visibleChatRollbackRequested")
}
