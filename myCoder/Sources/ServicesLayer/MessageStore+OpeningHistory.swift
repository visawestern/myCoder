import Foundation

import MyCoderCore
import MyCoderStorage

/// Отображаемый хвост локальной базы при обновлении удалённой истории.
package struct CachedOpeningHistory: Sendable {
    let messages: [Message]
    let start: Int
    let previousUsers: Int
    let navigator: [UserMessageIndexEntry]

    /// - Input: мост истории и id сессии.
    /// - Output: последний сохранённый снимок либо nil при отсутствии сообщений.
    /// - What: читает lite-части отдельно от UI; ничего не чинит и не пишет в SQLite.
    /// - Dependencies: MessageHistoryBridging, ChatWindowLogic.
    package static func read(for sessionID: String, bridge: any MessageHistoryBridging) -> CachedOpeningHistory? {
        let messages = bridge.loadMessageTail(sessionId: sessionID, take: ChatWindowLogic.initialTail)
        guard !messages.isEmpty else { return nil }
        let start = max(0, bridge.messageCount(sessionId: sessionID) - messages.count)
        return CachedOpeningHistory(
            messages: messages, start: start,
            previousUsers: bridge.userMessageCountBefore(sessionId: sessionID, index: start),
            navigator: bridge.loadNavigatorIndex(sessionId: sessionID))
    }
}

/// Опоздавшая страница не может заменить сохранённый локальный снимок.
package enum CachedOpeningHistorySync {
    /// - Input: упорядоченные id в начале запроса, сейчас и в ответе сервера.
    /// - Output: количество пересекающихся строк, которые надо пропустить, либо nil.
    /// - What: принимает только однозначный хвост с уникальными id после
    ///   совпадающей непрерывной границы; неизвестный порядок не угадывается.
    /// - Dependencies: Array, Set.
    package static func overlappingPrefixCount(
        original: [String], current: [String], remote: [String]
    ) -> Int? {
        guard original == current, let anchor = current.last,
              Set(current).count == current.count, Set(remote).count == remote.count,
              !remote.contains(where: \.isEmpty),
              let match = remote.firstIndex(of: anchor) else { return nil }
        let count = match + 1
        guard count < remote.count,
              current.suffix(count).elementsEqual(remote.prefix(count)),
              Set(current).isDisjoint(with: remote.dropFirst(count)) else { return nil }
        return count
    }
}

extension MessageStore {
    /// - Input: нет.
    /// - Output: предыдущая загрузка отменена, её id больше не принимается.
    /// - What: старый ответ не меняет ленту или индикатор нового открытия.
    /// - Dependencies: Task.
    @MainActor
    package func cancelOpeningHistory() {
        guard openingHistoryID != nil else { return }
        openingHistoryID = nil
        openingHistory?.cancel()
        openingHistory = nil
        loadingSessionID = nil
    }

    /// - Input: id текущей сессии, её локальный снимок.
    /// - Output: true, если сохранённый хвост стал видимым.
    /// - What: публикует только для пустой ленты; не замещает живой ответ,
    ///   который мог появиться, пока SQLite читался в фоне.
    /// - Dependencies: SessionFeed, UserMessageIndexLogic, scheduleMarkdownPrewarm.
    @MainActor
    @discardableResult
    package func displayCachedOpeningHistory(_ cached: CachedOpeningHistory, sessionID: String) -> Bool {
        guard sessionID == currentSessionID else { return false }
        var feed = feeds[sessionID] ?? SessionFeed()
        guard feed.messages.isEmpty, feed.detachedStreaming.isEmpty, !feed.hasNewerMessages else { return false }
        objectWillChange.send()
        feed.messages = cached.messages
        feed.windowStart = cached.start
        feed.hasMoreMessages = cached.start > 0
        feed.olderUserMessageCount = cached.previousUsers
        feed.navigatorIndex = UserMessageIndexLogic.merging(messages: cached.messages, into: cached.navigator)
        feeds[sessionID] = feed
        scheduleMarkdownPrewarm(for: cached.messages)
        return true
    }
}
