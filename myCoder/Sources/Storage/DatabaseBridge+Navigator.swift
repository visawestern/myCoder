import Foundation
import MyCoderCore

/// A contiguous slice of a session's history plus its position in the WHOLE
/// session. A navigator jump can land in the middle of a chat, so the store
/// must know whether older AND newer rows remain instead of assuming the feed
/// is always the newest tail.
package struct MessageWindow {
    package let messages: [Message]
    /// 0-based position of `messages.first` in the session's total order.
    package let startIndex: Int
    package let totalCount: Int

    package init(messages: [Message], startIndex: Int, totalCount: Int) {
        self.messages = messages
        self.startIndex = startIndex
        self.totalCount = totalCount
    }

    package var endIndex: Int { startIndex + messages.count }
    package var hasOlder: Bool { startIndex > 0 }
    package var hasNewer: Bool { endIndex < totalCount }
}

extension DatabaseBridge {

    /// Session-wide navigator index: every user message, not just the loaded
    /// page. Built from a lightweight `substr` query so huge pastes are not
    /// materialised in memory.
    ///
    /// - Parameter sessionId: chat session id.
    /// - Returns: numbered entries in display order (empty on DB failure).
    /// - Input: `sessionId` — String
    /// - Output: [UserMessageIndexEntry]
    /// - What: Session-wide navigator index: every user message, not just the loaded page. Built from a lightweight `substr` query so huge pastes are not materialised in memory.
    /// - Dependencies: `UserMessageIndexEntry`, `UserMessageIndexLogic.entries`
    package func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] {
        let records = AppLog.attempt("Load navigator index of \(sessionId)") {
            try db.getUserMessageIndex(sessionId: sessionId)
        } ?? []
        return UserMessageIndexLogic.entries(from: records)
    }

    /// Number of visible user messages before a global message position.
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - index: 0-based global position.
    /// - Returns: user-message count before that position.
    /// - Input: `sessionId` — String, `index` — Int
    /// - Output: Int
    /// - What: Number of visible user messages before a global message position.
    /// - Dependencies: нет
    package func userMessageCountBefore(sessionId: String, index: Int) -> Int {
        AppLog.attempt("Count user messages before \(index) in \(sessionId)") {
            try db.countUserMessagesBefore(sessionId: sessionId, index: index)
        } ?? 0
    }

    /// Load a window centred on one message. Used when the navigator asks for
    /// a message that is not in the current feed: the app can jump straight to
    /// the first question of a 10k-message chat without paging through every
    /// intermediate page.
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - messageID: target message id.
    ///   - before: rows to include above the target.
    ///   - after: rows to include below the target.
    /// - Returns: the window, or nil if this session does not own the target at the expected rank.
    /// - Input: `sessionId` — String, `messageID` — String, `before` — Int, `after` — Int
    /// - Output: MessageWindow?
    /// - What: Load a window centred on one message. Used when the navigator asks for a message that is not in the current feed: the app can jump straight to the first question of a 10k-message chat without paging through every intermediate page.
    /// - Dependencies: `MessageWindow`
    package func loadMessageWindow(
        sessionId: String,
        messageID: String,
        before: Int,
        after: Int
    ) -> MessageWindow? {
        guard let position = AppLog.attempt("Find position of message \(messageID)", {
            try db.messagePosition(sessionId: sessionId, messageID: messageID)
        }) ?? nil else { return nil }
        let total = AppLog.attempt("Count messages of \(sessionId)") {
            try db.countMessages(sessionId: sessionId)
        } ?? 0
        guard total > 0 else { return nil }
        let start = max(0, position - max(0, before))
        let end = min(total, position + max(0, after) + 1)
        guard end > start else { return nil }
        let messages = loadMessages(
            sessionId: sessionId,
            limit: end - start,
            offset: start
        )
        // Paging is a separate read. If history changed after resolving the
        // target's rank, never replace the visible feed with the wrong window.
        let targetIndex = position - start
        guard messages.indices.contains(targetIndex), messages[targetIndex].id == messageID else { return nil }
        return MessageWindow(
            messages: messages,
            startIndex: start,
            totalCount: total
        )
    }

    /// One page immediately before a global position.
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - beforeIndex: global position of the current first loaded row.
    ///   - pageSize: maximum rows to fetch.
    /// - Returns: page in display order plus whether even older rows remain.
    /// - Input: `sessionId` — String, `beforeIndex` — Int, `pageSize` — Int
    /// - Output: (messages: [Message], hasMore: Bool)
    /// - What: One page immediately before a global position.
    /// - Dependencies: `Message`
    package func loadOlderPage(
        sessionId: String,
        beforeIndex: Int,
        pageSize: Int
    ) -> (messages: [Message], hasMore: Bool) {
        let boundedBefore = max(0, beforeIndex)
        guard boundedBefore > 0, pageSize > 0 else { return ([], false) }
        let take = min(pageSize, boundedBefore)
        let offset = boundedBefore - take
        let page = loadMessages(sessionId: sessionId, limit: take, offset: offset)
        return (page, offset > 0)
    }

    /// One page immediately after a global position.
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - afterIndex: global position one past the current last loaded row.
    ///   - pageSize: maximum rows to fetch.
    /// - Returns: page in display order plus whether even newer rows remain.
    /// - Input: `sessionId` — String, `afterIndex` — Int, `pageSize` — Int
    /// - Output: (messages: [Message], hasMore: Bool)
    /// - What: One page immediately after a global position.
    /// - Dependencies: `Message`
    package func loadNewerPage(
        sessionId: String,
        afterIndex: Int,
        pageSize: Int
    ) -> (messages: [Message], hasMore: Bool) {
        let total = messageCount(sessionId: sessionId)
        let start = max(0, afterIndex)
        guard start < total, pageSize > 0 else { return ([], false) }
        let take = min(pageSize, total - start)
        let page = loadMessages(sessionId: sessionId, limit: take, offset: start)
        return (page, start + page.count < total)
    }
}
