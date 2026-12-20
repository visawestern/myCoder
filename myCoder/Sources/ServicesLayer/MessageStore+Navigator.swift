import Foundation

import MyCoderCore
import MyCoderStorage

extension MessageStore {
    // MARK: - Navigator jump and bidirectional paging

    /// Rebuild the in-memory navigator index from the database and the rows
    /// currently in memory. Called after a history load; never on every
    /// streamed chunk (live appends update the index incrementally).
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - extra: freshly loaded rows that may not be persisted yet.
    @MainActor
    /// - Input: `sessionId` — String, `extra` — [Message]
    /// - Output: нет
    /// - What: Rebuild the in-memory navigator index from the database and the rows currently in memory. Called after a history load; never on every streamed chunk (live appends update the index incrementally).
    /// - Dependencies: `Message`, `UserMessageIndexLogic.merging`
    package func refreshNavigatorIndex(sessionId: String, using extra: [Message] = []) {
        guard var feed = feeds[sessionId] else { return }
        let merged = UserMessageIndexLogic.merging(
            messages: feed.messages + extra,
            into: dbBridge.loadNavigatorIndex(sessionId: sessionId)
        )
        guard merged != feed.navigatorIndex else { return }
        objectWillChange.send()
        feed.navigatorIndex = merged
        feeds[sessionId] = feed
    }

    /// Replace the visible feed with a window around one message.
    ///
    /// This is what makes "click the first question of a 10k-message chat"
    /// instant: the database returns the target window directly instead of the
    /// app paging through hundreds of intermediate pages.
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - messageID: target message id.
    ///   - context: rows kept above and below the target.
    /// - Returns: true when the message is now in the feed.
    @MainActor
    @discardableResult
    /// - Input: `sessionId` — String, `messageID` — String, `context` — Int
    /// - Output: Bool
    /// - What: Replace the visible feed with a window around one message.
    /// - Dependencies: `InterruptedTurnRepairLogic.repaired`, `SessionFeed`, `UserMessageIndexLogic.merging`
    package func jumpToMessage(
        sessionId: String,
        messageID: String,
        context: Int = 12
    ) -> Bool {
        guard currentSessionID == sessionId else { return false }
        if feeds[sessionId]?.messages.contains(where: { $0.id == messageID }) == true {
            return true
        }
        // Keep pending edits in memory while paging to the requested message.
        if !unacknowledgedHistoryIDs(sessionID: sessionId).isEmpty {
            return loadOlderUntilContains(sessionId: sessionId, messageID: messageID)
        }
        guard let window = dbBridge.loadMessageWindow(
            sessionId: sessionId,
            messageID: messageID,
            before: context,
            after: context
        ) else { return false }

        let repairedMessages = InterruptedTurnRepairLogic.repaired(window.messages)
        // Живой стрим не хороним DB-копией: как в loadFromDatabase, in-memory
        // стримящие строки поверх отремонтированного хвоста.
        let liveByID = Dictionary(
            uniqueKeysWithValues: (feeds[sessionId]?.messages ?? [])
                .filter(\.isStreaming).map { ($0.id, $0) }
        )
        var mergedMessages = repairedMessages
        for index in mergedMessages.indices {
            if let live = liveByID[mergedMessages[index].id] {
                mergedMessages[index] = live
            }
        }
        objectWillChange.send()
        var feed = feeds[sessionId] ?? SessionFeed()
        feed.messages = mergedMessages
        // F-R7-2: живые стримы вне окна уходят в detached, а не выбрасываются.
        let windowIDs = Set(repairedMessages.map(\.id))
        let evicted = (feeds[sessionId]?.messages ?? []).filter {
            $0.isStreaming && !windowIDs.contains($0.id)
        }
        var stash = feed.detachedStreaming
        for message in evicted {
            if let existing = stash.firstIndex(where: { $0.id == message.id }) {
                stash[existing] = message
            } else {
                stash.append(message)
            }
        }
        feed.detachedStreaming = stash
        feed.windowStart = window.startIndex
        feed.hasMoreMessages = window.hasOlder
        feed.hasNewerMessages = window.hasNewer
        feed.olderUserMessageCount = dbBridge.userMessageCountBefore(
            sessionId: sessionId,
            index: window.startIndex
        )
        if feed.navigatorIndex.isEmpty {
            feed.navigatorIndex = dbBridge.loadNavigatorIndex(sessionId: sessionId)
        }
        feed.navigatorIndex = UserMessageIndexLogic.merging(
            messages: repairedMessages,
            into: feed.navigatorIndex
        )
        feeds[sessionId] = feed
        scheduleMarkdownPrewarm(for: repairedMessages)
        refreshStreamingSessions()
        return true
    }

    /// Append one page immediately below a middle window. Without this the
    /// chat would dead-end after a jump to old history.
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - pageSize: maximum rows to append.
    /// - Returns: true when at least one newer message was appended.
    @MainActor
    @discardableResult
    /// - Input: `sessionId` — String, `pageSize` — Int
    /// - Output: Bool
    /// - What: Append one page immediately below a middle window. Without this the chat would dead-end after a jump to old history.
    /// - Dependencies: `InterruptedTurnRepairLogic.repaired`
    package func loadNewerFromDatabase(sessionId: String, pageSize: Int = 20) -> Bool {
        guard var feed = feeds[sessionId], feed.hasNewerMessages else { return false }
        let afterIndex = (feed.windowStart ?? 0) + feed.messages.count
        let page = dbBridge.loadNewerPage(
            sessionId: sessionId,
            afterIndex: afterIndex,
            pageSize: pageSize
        )
        let existingIDs = Set(feed.messages.map(\.id))
        let fresh = InterruptedTurnRepairLogic.repaired(
            page.messages.filter { !existingIDs.contains($0.id) }
        )
        guard !fresh.isEmpty else {
            feed.hasNewerMessages = false
            feeds[sessionId] = feed
            objectWillChange.send()
            return false
        }
        objectWillChange.send()
        feed.messages.append(contentsOf: fresh)
        feed.hasNewerMessages = page.hasMore
        feeds[sessionId] = feed
        scheduleMarkdownPrewarm(for: fresh)
        return true
    }

    /// Replace a middle window with the newest tail again (the scroll-to-
    /// bottom button after a jump).
    ///
    /// - Parameters:
    ///   - sessionId: chat session id.
    ///   - limit: tail size; nil loads the whole history.
    @MainActor
    /// - Input: `sessionId` — String, `limit` — Int?
    /// - Output: нет
    /// - What: Replace a middle window with the newest tail again (the scroll-to- bottom button after a jump).
    /// - Dependencies: `MessageHistoryBridging.persistInterruptedTurns`, `InterruptedTurnRepairLogic.repaired`, `SessionFeed`, `UserMessageIndexLogic.merging`
    package func resetToTail(sessionId: String, limit: Int? = nil) {
        streamingWriter.flushAll()
        guard currentSessionID == sessionId else { return }
        let rawMessages = dbBridge.loadMessageTail(sessionId: sessionId, take: limit)
        let unsaved = unacknowledgedHistoryIDs(sessionID: sessionId)
        let rows = (feeds[sessionId]?.messages ?? []) + (feeds[sessionId]?.detachedStreaming ?? [])
        let protectedRows = rows.filter { $0.isStreaming || unsaved.contains($0.id) }
        let protectedIDs = Set(protectedRows.map(\.id))
        let repairedMessages = rawMessages.map { message in
            unsaved.contains(message.id) ? message : InterruptedTurnRepairLogic.repaired(message)
        }
        dbBridge.persistInterruptedTurns(
            original: rawMessages, repaired: repairedMessages, excluding: protectedIDs, sessionId: sessionId
        )
        // Живой стрим не хороним DB-копией: in-memory стримящие строки
        // поверх отремонтированного хвоста, как в loadFromDatabase.
        let liveByID = Dictionary(protectedRows.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var mergedMessages = repairedMessages
        for index in mergedMessages.indices {
            if let live = liveByID[mergedMessages[index].id] {
                mergedMessages[index] = live
            }
        }
        // F-R7-2: сохраняем и те локальные строки, которых нет в хвосте базы.
        var mergedIDs = Set(mergedMessages.map(\.id))
        for message in protectedRows where mergedIDs.insert(message.id).inserted {
            mergedMessages.append(liveByID[message.id] ?? message)
        }
        objectWillChange.send()
        var feed = feeds[sessionId] ?? SessionFeed()
        feed.messages = mergedMessages
        feed.detachedStreaming = []
        let totalCount = dbBridge.messageCount(sessionId: sessionId)
        let start = max(0, totalCount - feed.messages.count)
        feed.windowStart = start
        feed.hasMoreMessages = start > 0
        feed.hasNewerMessages = false
        feed.olderUserMessageCount = dbBridge.userMessageCountBefore(
            sessionId: sessionId,
            index: start
        )
        if feed.navigatorIndex.isEmpty {
            feed.navigatorIndex = dbBridge.loadNavigatorIndex(sessionId: sessionId)
        }
        feed.navigatorIndex = UserMessageIndexLogic.merging(
            messages: feed.messages,
            into: feed.navigatorIndex
        )
        feeds[sessionId] = feed
        scheduleMarkdownPrewarm(for: feed.messages)
        refreshStreamingSessions()
    }
}
