import MyCoderCore
import MyCoderStorage

/// Chat notes and context reads bound to the database of the initiating window.
package struct WindowChatHistory: Sendable {
    private let database: DatabaseBridge

    package init(database: DatabaseBridge) {
        self.database = database
    }

    /// - Input: the existing note and its target chat.
    /// - Output: none; the owning bridge reports storage errors.
    /// - What: persists to the captured window's database.
    /// - Dependencies: DatabaseBridge.saveMessage.
    package func saveNote(_ note: Message, sessionID: String) {
        database.saveMessage(note, sessionId: sessionID)
    }

    /// - Input: a chat that is not displayed in the initiating window.
    /// - Output: the existing lightweight history projection.
    /// - What: reads only from the captured database.
    /// - Dependencies: DatabaseBridge.loadMessages.
    package func messages(sessionID: String) -> [Message] {
        database.loadMessages(sessionId: sessionID)
    }

    /// - Input: target chat and limit of latest rows.
    /// - Output: latest lightweight rows in display order.
    /// - What: allows detached readers to keep the same database owner.
    /// - Dependencies: DatabaseBridge.loadMessageTail.
    package func tail(sessionID: String, take: Int) -> [Message] {
        database.loadMessageTail(sessionId: sessionID, take: take)
    }
}
