import Foundation

import MyCoderCore

/// Окно видимой ленты: обрезка головы (W1, owner 2026-12-12), поиск
/// сообщения по лентам и публикация изменений не чаще кадра во время стрима.
/// Вынесено из MessageStore.swift ради лимита файла (600 строк).
extension MessageStore {

    /// Hysteresis pruning: the feed may grow `pruneBuffer` messages past
    /// `maxVisible` before old rows are dropped in one batch. This keeps
    /// appends cheap and only trims the visible chat when it is pinned to
    /// the bottom, where removed rows are far off-screen. Background feeds
    /// are never on screen, so they can always be trimmed.
    ///
    /// - Input: none (the visible feed).
    /// - Output: none; the visible feed may lose its oldest rows.
    /// - What: trims the visible chat once it is pinned to the bottom.
    /// - Dependencies: `prune(_:)`.
    package func pruneIfNeeded() {
        prune(visibleKey)
    }

    /// Trim one feed's head back to `maxVisible`.
    ///
    /// - Input: feed key (session id).
    /// - Output: none; the feed keeps its newest `maxVisible` rows.
    /// - What: dropped history stays reachable through upward paging
    ///   (`hasMoreMessages`, `windowStart`). A middle window (navigator jump)
    ///   and a head with streaming or unsaved rows are left alone.
    /// - Dependencies: `UserMessageNavigatorLogic.userMessageCount`.
    package func prune(_ key: String) {
        guard var feed = feeds[key], !feed.hasNewerMessages else { return }
        guard feed.messages.count > maxVisible + pruneBuffer else { return }
        if key == visibleKey && !isPinnedToBottom { return }

        let dropCount = feed.messages.count - maxVisible
        let dropped = feed.messages.prefix(dropCount)
        let unsaved = unacknowledgedHistoryIDs(sessionID: key)
        guard !dropped.contains(where: { $0.isStreaming || unsaved.contains($0.id) }) else { return }
        if let start = feed.windowStart {
            // A windowed feed remembers its global position, so dropping rows
            // from the top just moves the window forward.
            feed.windowStart = start + dropCount
        }
        feed.olderUserMessageCount += UserMessageNavigatorLogic.userMessageCount(Array(dropped))
        feed.messages.removeFirst(dropCount)
        feed.hasMoreMessages = true
        // Server paging asks for "the newest N"; N restarts from what is left.
        feed.historyLimit = feed.messages.count
        if key == visibleKey { objectWillChange.send() }
        feeds[key] = feed
    }

    /// Find a message in the feeds, visible feed first, searching from the end.
    ///
    /// - Input: message id.
    /// - Output: feed key and index, or nil.
    /// - What: S1 — a streamed chunk updates the last row of the visible
    ///   chat; scanning every feed front to back on every chunk was O(all
    ///   messages) per token.
    /// - Dependencies: `feeds`, `visibleKey`.
    package func locateFeedMessage(id: String) -> (String, Int)? {
        if let index = feeds[visibleKey]?.messages.lastIndex(where: { $0.id == id }) {
            return (visibleKey, index)
        }
        for (key, feed) in feeds where key != visibleKey {
            if let index = feed.messages.lastIndex(where: { $0.id == id }) {
                return (key, index)
            }
        }
        return nil
    }

    /// Publish a change, at most once per frame while a reply streams.
    ///
    /// - Input: `coalescing` — true for a delta of a streaming message.
    /// - Output: true only when `objectWillChange` fired synchronously, false if coalesced or deferred.
    /// - What: S2 — tokens arrive dozens of times a second; re-rendering the
    ///   chat for each one starved the main thread and the stream stuttered.
    ///   Every other change publishes immediately.
    /// - Dependencies: `ChatWindowLogic.shouldPublishStreamingNow`.
    @discardableResult
    package func publishChange(coalescing: Bool) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard coalescing,
              !ChatWindowLogic.shouldPublishStreamingNow(lastPublish: lastStreamingPublishAt, now: now) else {
            lastStreamingPublishAt = now
            objectWillChange.send()
            return true
        }
        guard !isStreamingPublishScheduled else { return false }
        isStreamingPublishScheduled = true
        let delay = max(0, ChatWindowLogic.streamingPublishInterval - (now - lastStreamingPublishAt))
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.isStreamingPublishScheduled = false
            self.lastStreamingPublishAt = ProcessInfo.processInfo.systemUptime
            self.objectWillChange.send()
        }
        return false
    }
}
