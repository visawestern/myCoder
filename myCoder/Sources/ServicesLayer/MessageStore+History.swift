import Foundation

import MyCoderCore
import MyCoderStorage
/// History loading, bidirectional paging and the session-wide navigator
/// index. Split out of `MessageStore.swift` to keep every file under the
/// 600-line limit and to make history logic independently testable.
extension MessageStore {
    // MARK: - History

    /// Загрузить сообщения сессии из локальной БД (вместо API).
    /// Грузит ХВОСТ (новейшие `limit`) — oldest-first прятал бы все новые
    /// сообщения, как только сессия перерастает страницу.
    @MainActor
    /// - Input: `sessionId` — String, `limit` — Int?
    /// - Output: нет
    /// - What: Загрузить сообщения сессии из локальной БД (вместо API). Грузит ХВОСТ (новейшие `limit`) — oldest-first прятал бы все новые сообщения, как только сессия перерастает страницу.
    /// - Dependencies: `MessageHistoryBridging.persistInterruptedTurns`, `InterruptedTurnRepairLogic.repaired`, `SessionFeed`, `UserMessageIndexLogic.merging`
    package func loadFromDatabase(sessionId: String, limit: Int? = nil) {
        // История читается из БД — сначала сбросим отложенные записи, иначе
        // БД может оказаться старше уже показанного в памяти ответа.
        streamingWriter.flushAll()
        self.currentSessionID = sessionId
        // F-R3-7: активное СРЕДНЕЕ окно (прыжок навигатора) не перезагружаем
        // хвостом: подмешивание хвоста рвало непрерывность окна, а
        // пересчёт windowStart как для хвоста делал новые строки недостижимыми.
        if feeds[sessionId]?.hasNewerMessages == true { return }
        let rawMessages = dbBridge.loadMessageTail(sessionId: sessionId, take: limit)
        // Мёртвые ходы (приложение умерло посреди ответа) ремонтируем при
        // загрузке и пишем ремонт обратно — иначе «Waiting for …» вечно
        // выглядит живым. Живой стрим в памяти не хороним и не перезаписываем.
        let protectedIDs = Set(
            ((feeds[sessionId]?.messages ?? []) + (feeds[sessionId]?.detachedStreaming ?? []))
                .filter(\.isStreaming).map(\.id)
        ).union(unsavedHistoryIDs[sessionId] ?? [])
        let loadedMessages = InterruptedTurnRepairLogic.repaired(rawMessages)
        dbBridge.persistInterruptedTurns(
            original: rawMessages, repaired: loadedMessages, excluding: protectedIDs, sessionId: sessionId
        )

        objectWillChange.send()
        var feed = feeds[sessionId] ?? SessionFeed()
        if feed.messages.isEmpty {
            feed.messages = loadedMessages
        } else {
            // Refresh of a chat that already has a live feed: keep newer
            // in-memory rows (a running stream can be ahead of the database)
            // and only fill in messages this feed does not know yet.
            var indexByID = Dictionary(
                uniqueKeysWithValues: feed.messages.enumerated().map { ($1.id, $0) }
            )
            for message in loadedMessages {
                if let index = indexByID[message.id] {
                    if !protectedIDs.contains(message.id) {
                        feed.messages[index] = message
                    }
                } else {
                    feed.messages.append(message)
                    indexByID[message.id] = feed.messages.count - 1
                }
            }
        }

        // F-R7-2: вытесненные стримы поверх DB-копий, затем stash пуст.
        if !feed.detachedStreaming.isEmpty {
            var indexByID = Dictionary(
                uniqueKeysWithValues: feed.messages.enumerated().map { ($1.id, $0) }
            )
            for message in feed.detachedStreaming {
                if let index = indexByID[message.id] {
                    feed.messages[index] = message
                } else {
                    feed.messages.append(message)
                    indexByID[message.id] = feed.messages.count - 1
                }
            }
            feed.detachedStreaming = []
        }

        let totalCount = dbBridge.messageCount(sessionId: sessionId)
        let start = max(0, totalCount - feed.messages.count)
        feed.windowStart = start
        feed.hasMoreMessages = start > 0
        feed.hasNewerMessages = false
        feed.olderUserMessageCount = dbBridge.userMessageCountBefore(
            sessionId: sessionId,
            index: start
        )
        // Build the session-wide navigator list once per chat load. The DB
        // query reads only a short prefix of each user message.
        let storedIndex = dbBridge.loadNavigatorIndex(sessionId: sessionId)
        feed.navigatorIndex = UserMessageIndexLogic.merging(
            messages: feed.messages,
            into: storedIndex
        )
        feeds[sessionId] = feed
        refreshStreamingSessions()
        scheduleMarkdownPrewarm(for: feed.messages)
    }

    /// Догрузить одну страницу более старых сообщений из локальной БД
    /// (для сессий без серверной истории: local/auto-free). Дубликаты по id
    /// пропускаются — хвост мог сдвинуться живыми дописываниями.
    @MainActor
    @discardableResult
    /// - Input: `sessionId` — String, `pageSize` — Int
    /// - Output: Bool
    /// - What: Догрузить одну страницу более старых сообщений из локальной БД (для сессий без серверной истории: local/auto-free). Дубликаты по id пропускаются — хвост мог сдвинуться живыми дописываниями.
    /// - Dependencies: `SessionFeed`, `InterruptedTurnRepairLogic.repaired`
    package func loadOlderFromDatabase(sessionId: String, pageSize: Int = 20) -> Bool {
        var feed = feeds[sessionId] ?? SessionFeed()
        // A middle window has a real global start. A tail feed without one
        // computes it from the total count, preserving the old behaviour.
        let start = feed.windowStart
            ?? max(0, dbBridge.messageCount(sessionId: sessionId) - feed.messages.count)
        let page = dbBridge.loadOlderPage(
            sessionId: sessionId,
            beforeIndex: start,
            pageSize: pageSize
        )
        let existingIDs = Set(feed.messages.map(\.id))
        let fresh = InterruptedTurnRepairLogic.repaired(
            page.messages.filter { !existingIDs.contains($0.id) }
        )
        guard !fresh.isEmpty else {
            feed.windowStart = start
            feed.hasMoreMessages = page.hasMore
            feeds[sessionId] = feed
            objectWillChange.send()
            return false
        }
        if sessionId == visibleKey { onWillPrependOlder?() }
        objectWillChange.send()
        feed.messages = fresh + feed.messages
        feed.windowStart = max(0, start - fresh.count)
        feed.hasMoreMessages = page.hasMore
        feed.olderUserMessageCount = dbBridge.userMessageCountBefore(
            sessionId: sessionId,
            index: feed.windowStart ?? 0
        )
        feeds[sessionId] = feed
        return true
    }

    /// - Input: ответ сервера.
    /// - Output: локальное сообщение.
    /// - What: маппит роли, части, reasoning и вложенные изображения.
    /// - Dependencies: `MimoMessageResponse`, `Message`, `MessagePartContent`, `ClipboardImage`.
    package static func message(from serverMsg: MimoMessageResponse) -> Message {
        let role: MessageRole = serverMsg.info?.role == "user" ? .user : .assistant
        var content = ""
        var reasoningText = ""
        var parts: [MessagePartContent] = []
        var attachedImages: [ClipboardImage] = []

        if let responseParts = serverMsg.parts {
            for part in responseParts {
                switch part {
                case .text(let t):
                    content = t
                    parts.append(.text(t))
                case .reasoning(let r):
                    reasoningText = r
                    parts.append(.reasoning(r))
                case .stepStart:
                    parts.append(.stepStart)
                case .stepFinish:
                    parts.append(.stepFinish)
                case .toolInvocation(let name, let input, let result, let callID):
                    parts.append(.toolCall(name: name, args: input ?? "{}", result: result, callID: callID))
                case .image(let mediaType, let data):
                    parts.append(.image(base64: data, mimeType: mediaType))
                    if role == .user, !data.isEmpty {
                        attachedImages.append(ClipboardImage(base64: data, mimeType: mediaType))
                    }
                case .other:
                    break
                }
            }
        }

        if content.isEmpty {
            content = serverMsg.textContent
        }

        return Message(
            id: serverMsg.info?.id ?? UUID().uuidString,
            role: role,
            content: content,
            parts: parts,
            reasoning: reasoningText,
            isFinished: true,
            attachedImages: attachedImages.isEmpty ? nil : attachedImages
        )
    }

    /// Вставить сверху уже сконвертированные сообщения сервера.
    ///
    /// - Input: сообщения в порядке отображения (весь присланный хвост).
    /// - Output: true, если добавлены новые строки.
    /// - What: конвертация идёт в фоне (`loadHistory`), здесь — только
    ///   вставка на главном потоке.
    /// - Dependencies: `onWillPrependOlder`, `UserMessageIndexLogic`.
    @MainActor
    @discardableResult
    package func mergeOlderMessages(converted loadedMessages: [Message]) -> Bool {
        let existingIDs = Set(messages.map(\.id))
        let newMessages = loadedMessages.filter { !existingIDs.contains($0.id) }
        let allServerIDs = Set(loadedMessages.map(\.id))

        guard !newMessages.isEmpty else {
            hasMoreMessages = false
            return false
        }

        onWillPrependOlder?()
        objectWillChange.send()
        var feed = feeds[visibleKey] ?? SessionFeed()
        if let start = feed.windowStart {
            feed.windowStart = max(0, start - newMessages.count)
            feed.olderUserMessageCount = dbBridge.userMessageCountBefore(
                sessionId: visibleKey,
                index: feed.windowStart ?? 0
            )
        }
        feed.messages = newMessages + feed.messages
        feed.navigatorIndex = UserMessageIndexLogic.merging(
            messages: feed.messages,
            into: feed.navigatorIndex
        )
        feeds[visibleKey] = feed

        let localIDs = Set(messages.map(\.id))
        if allServerIDs.isSubset(of: localIDs) {
            hasMoreMessages = false
        }
        scheduleMarkdownPrewarm(for: newMessages)
        return true
    }

    /// Incremental refresh: keeps existing messages untouched, updates changed
    /// ones in place and appends only the genuinely new tail. Never clears the
    /// feed, so unchanged rows are not re-created (no screen flicker).
    @MainActor
    @discardableResult
    /// - Input: `serverMessages` — [MimoMessageResponse]
    /// - Output: Int
    /// - What: Incremental refresh: keeps existing messages untouched, updates changed ones in place and appends only the genuinely new tail. Never clears the feed, so unchanged rows are not re-created (no screen flicker).
    /// - Dependencies: `MimoMessageResponse`, `SessionFeed`, `UserMessageIndexLogic.merging`
    package func mergeLatestMessages(from serverMessages: [MimoMessageResponse]) -> Int {
        let incoming = serverMessages.map { Self.message(from: $0) }
        var appendedCount = 0

        objectWillChange.send()
        var feed = feeds[visibleKey] ?? SessionFeed()
        for message in incoming {
            if let index = feed.messages.firstIndex(where: { $0.id == message.id }) {
                if unsavedHistoryIDs[visibleKey]?.contains(message.id) != true,
                   Self.hasDisplayChanges(existing: feed.messages[index], incoming: message) {
                    feed.messages[index] = message
                }
            } else {
                feed.messages.append(message)
                appendedCount += 1
            }
        }
        // A server tail refresh means the feed is pinned to the newest rows
        // again; any previous middle-window state is no longer valid. The
        // local index cannot prove there is nothing older (the server may hold
        // rows this client never persisted), so visibility falls back to the
        // server pagination flag until a local page establishes the index.
        feed.windowStart = nil
        feed.hasNewerMessages = false
        feed.navigatorIndex = UserMessageIndexLogic.merging(
            messages: feed.messages,
            into: dbBridge.loadNavigatorIndex(sessionId: visibleKey)
        )
        feeds[visibleKey] = feed

        scheduleMarkdownPrewarm(for: incoming)
        return appendedCount
    }

    /// - Input: текущее и новое сообщение.
    /// - Output: true, если отображаемые поля изменились.
    /// - What: сравнивает content, reasoning и число частей.
    /// - Dependencies: `Message`.
    package static func hasDisplayChanges(existing: Message, incoming: Message) -> Bool {
        existing.content != incoming.content
            || existing.reasoning != incoming.reasoning
            || existing.parts.count != incoming.parts.count
    }

    /// Подгрузить с сервера страницу старых сообщений чата.
    ///
    /// - Input: id чата, клиент сервера, флаг серверного чата.
    /// - Output: true, если в ленту этого чата добавлены строки.
    /// - What: все поля ленты (`messages`, `hasMoreMessages`,
    ///   `currentHistoryLimit`) — поля ВИДИМОГО чата. Пока шёл запрос,
    ///   пользователь мог открыть другой чат; тогда ответ выбрасывается, а не
    ///   вставляется в чужую ленту (ревью 2026-12-13, A1).
    /// - Dependencies: `MimoServeClient.getMessages`, `mergeOlderMessages`.
    @MainActor
    package func loadHistory(sessionID: String, client: MimoServeClient,
                     useServer: Bool = true) async -> Bool {
        // Локальный чат без сервера не должен вешать индикатор «загрузка старых
        // сообщений» на сетевом запросе, который никогда не вернётся.
        guard useServer else { return false }
        guard currentSessionID == sessionID else { return false }
        guard !isLoadingOlder, hasMoreMessages else { return false }
        isLoadingOlder = true
        defer { isLoadingOlder = false }

        do {
            let requestedLimit = MessageHistoryPaginationLogic.nextLimit(after: currentHistoryLimit)
            let serverMessages = try await client.getMessages(
                sessionID: sessionID,
                limit: requestedLimit
            )
            guard currentSessionID == sessionID else { return false }
            guard !serverMessages.isEmpty else {
                hasMoreMessages = false
                return false
            }
            // Сервер присылает весь хвост целиком: конвертация (с base64
            // картинок) — в фоне, не в тике прокрутки (P1).
            // Ответ сервера и `Message` — `Sendable`-значения (книга, п. 4.2),
            // поэтому пересекают границу задачи без обёртки.
            let converted = await Task.detached(priority: .userInitiated) {
                serverMessages.map { MessageStore.message(from: $0) }
            }.value
            guard currentSessionID == sessionID else { return false }
            let loadedNewMessages = mergeOlderMessages(converted: converted)
            currentHistoryLimit = requestedLimit
            hasMoreMessages = loadedNewMessages
                && MessageHistoryPaginationLogic.hasMore(
                    receivedCount: serverMessages.count,
                    requestedLimit: requestedLimit
                )
            return loadedNewMessages
        } catch {
            if currentSessionID == sessionID { hasMoreMessages = false }
            return false
        }
    }

    /// W1: global position of the visible feed's first row in the local
    /// database; nil for a feed that came from the server.
    package var visibleWindowStart: Int? {
        feeds[visibleKey]?.windowStart
    }

    /// Page older rows from the local database until a message is loaded.
    ///
    /// - Input: session id, target message id.
    /// - Output: true when the target is in the feed.
    /// - What: W1 — the feed is a window now, so a navigator or focus jump to
    ///   an older message pages it in (big pages, synchronous local reads);
    ///   the extra rows are trimmed again once the chat is back at the bottom.
    /// - Dependencies: `loadOlderFromDatabase`, `ChatWindowLogic`.
    @MainActor
    @discardableResult
    package func loadOlderUntilContains(sessionId: String, messageID: String) -> Bool {
        var pages = 0
        while !(feeds[sessionId]?.messages.contains(where: { $0.id == messageID }) ?? false) {
            guard pages < ChatWindowLogic.seekPageLimit,
                  feeds[sessionId]?.hasMoreMessages ?? true,
                  loadOlderFromDatabase(sessionId: sessionId, pageSize: ChatWindowLogic.seekPageSize) else {
                return false
            }
            pages += 1
        }
        return true
    }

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
        // При несохранённых правках расширяем окно, чтобы не вытеснить их копиями из БД.
        if unsavedHistoryIDs[sessionId] != nil {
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
        let unsaved = unsavedHistoryIDs[sessionId] ?? []
        let rows = (feeds[sessionId]?.messages ?? []) + (feeds[sessionId]?.detachedStreaming ?? [])
        let protectedRows = rows.filter { $0.isStreaming || unsaved.contains($0.id) }
        let protectedIDs = Set(protectedRows.map(\.id))
        let repairedMessages = InterruptedTurnRepairLogic.repaired(rawMessages)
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
