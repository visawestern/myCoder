import Foundation

import MyCoderCore
import MyCoderStorage
/// History loading, bidirectional paging and the session-wide navigator
/// index. Split out of `MessageStore.swift` to keep every file under the
/// 600-line limit and to make history logic independently testable.
extension MessageStore {
    // MARK: - History

    /// - Input: the exact persisted chat whose history is being read.
    /// - Output: rows not replaceable by crash recovery or an older SQLite projection.
    /// - What: a paused tool question is a live turn even when the row is not streaming.
    /// - Dependencies: the bound window phase center and retained feed rows.
    @MainActor
    func protectedHistoryIDs(sessionID: String) -> Set<String> {
        let feed = feeds[sessionID]
        var ids = unacknowledgedHistoryIDs(sessionID: sessionID)
        ids.formUnion(((feed?.messages ?? []) + (feed?.detachedStreaming ?? [])).lazy.filter(\.isStreaming).map(\.id))
        if let id = activeHistoryAssistantID(sessionID: sessionID) { ids.insert(id) }
        if let activity = historyTurnPhases?.workspaceActivity {
            ids.formUnion(activity.protectedAssistantIDs(in: sessionID))
        }
        return ids
    }

    /// - Input: conversation in this history store's bound window.
    /// - Output: exact assistant row of the active attempt, if assigned.
    /// - What: rechecks the current receipt, rather than inferring liveness from a phase label.
    /// - Dependencies: TurnPhaseCenter.
    @MainActor
    private func activeHistoryAssistantID(sessionID: String) -> String? {
        guard let phases = historyTurnPhases, let turn = phases.turn(for: sessionID),
              phases.isActive(turn) else { return nil }
        return turn.assistantID
    }

    /// - Input: SQLite tail and its owning conversation.
    /// - Output: the repaired display projection and the snapshots protected at read time.
    /// - What: both tail entry points use the same live-row fence for local repair.
    /// - Dependencies: protectedHistoryIDs, InterruptedTurnRepairLogic, MessageHistoryBridging.
    @MainActor
    func recoverHistoryTail(_ raw: [Message], sessionID: String) -> (messages: [Message], protectedIDs: Set<String>) {
        let protectedIDs = protectedHistoryIDs(sessionID: sessionID)
        let messages = raw.map {
            protectedIDs.contains($0.id) ? $0 : InterruptedTurnRepairLogic.repaired($0)
        }
        dbBridge.persistInterruptedTurns(
            original: raw, repaired: messages, excluding: protectedIDs, sessionId: sessionID,
            mayRepair: { id in
                !protectedHistoryIDs(sessionID: sessionID).contains(id)
            }
        )
        return (messages, protectedIDs)
    }

    /// Загрузить сообщения сессии из локальной БД (вместо API).
    /// Грузит ХВОСТ (новейшие `limit`) — oldest-first прятал бы все новые
    /// сообщения, как только сессия перерастает страницу.
    @MainActor
    /// - Input: сессия, лимит, отложенный навигатор и необязательный локальный запрос пассивного открытия.
    /// - Output: только необязательное подтверждение происхождения первой страницы, без изменения канонической истории.
    /// - What: Загрузить сообщения сессии из локальной БД (вместо API). Грузит ХВОСТ (новейшие `limit`) — oldest-first прятал бы все новые сообщения, как только сессия перерастает страницу.
    /// - Dependencies: `recoverHistoryTail`, `protectedHistoryIDs`, `SessionFeed`, `UserMessageIndexLogic.merging`
    @discardableResult
    package func loadFromDatabase(
        sessionId: String, limit: Int? = nil, deferNavigator: Bool = false,
        passiveOpening: PassiveLocalOpeningReadRequest? = nil
    ) -> PassiveLocalOpeningReadResult? {
        cancelOpeningNavigatorRead()
        // История читается из БД — сначала сбросим отложенные записи, иначе
        // БД может оказаться старше уже показанного в памяти ответа.
        streamingWriter.flushAll()
        self.currentSessionID = sessionId
        let visit = partsHydrationVisitID
        let passiveCompletion = capturePassiveLocalHistoryCompletion(sessionID: sessionId, visitID: visit)
        // F-R3-7: активное СРЕДНЕЕ окно (прыжок навигатора) не перезагружаем
        // хвостом: подмешивание хвоста рвало непрерывность окна, а
        // пересчёт windowStart как для хвоста делал новые строки недостижимыми.
        if let feed = feeds[sessionId], feed.hasNewerMessages {
            if feed.navigatorPresentation == .pendingLocal {
                loadOpeningNavigatorInBackground(sessionID: sessionId)
            }
            return nil
        }
        // Capture only scalar generation/write evidence before the ordinary raw read.
        // A changed or unknown database later keeps the broad source notification.
        let navigatorCanonicalEpoch = deferNavigator ? captureOpeningNavigatorCanonicalEpoch() : nil
        let openingRead = readPassiveLocalOpeningIfOwned(
            passiveOpening, sessionID: sessionId, limit: limit, deferNavigator: deferNavigator
        )
        // An attempted witness read is the original canonical read, even
        // when proof is absent. Never retry it just to manufacture a receipt.
        let rawMessages = openingRead?.messages ?? dbBridge.loadMessageTail(sessionId: sessionId, take: limit)
        let (loadedMessages, protectedAtRead) = recoverHistoryTail(rawMessages, sessionID: sessionId)

        objectWillChange.send()
        if deferNavigator, currentSessionID != sessionId || partsHydrationVisitID != visit { return nil }
        let retainIDs = protectedAtRead.union(protectedHistoryIDs(sessionID: sessionId))
        var feed = feeds[sessionId] ?? SessionFeed()
        let openingWasCold = openingRead != nil && feed.messages.isEmpty && feed.detachedStreaming.isEmpty
            && feed.windowStart == nil && feed.navigatorIndex.isEmpty
        if feed.messages.isEmpty {
            feed.messages = loadedMessages
        } else {
            // The older disk copy cannot replace a live stream or an
            // unacknowledged local answer. Other retained rows still refresh.
            var indexByID = Dictionary(
                uniqueKeysWithValues: feed.messages.enumerated().map { ($1.id, $0) }
            )
            for message in loadedMessages {
                if let index = indexByID[message.id] {
                    if !retainIDs.contains(message.id) {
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
        let previousStart = feed.windowStart
        feed.windowStart = start
        feed.hasMoreMessages = start > 0
        feed.hasNewerMessages = false
        if deferNavigator {
            // Tail rows and the numeric page boundary are ready. The
            // session-wide index must not delay their first publication.
            if start != previousStart { feed.olderUserMessageCount = 0 }
            if feed.navigatorPresentation != .complete {
                feed.navigatorPresentation = .pendingLocal
                feed.navigatorIndex = UserMessageIndexLogic.entries(fromMessages: feed.messages)
            }
        } else {
            feed.olderUserMessageCount = dbBridge.userMessageCountBefore(sessionId: sessionId, index: start)
            feed.navigatorIndex = UserMessageIndexLogic.merging(
                messages: feed.messages,
                into: dbBridge.loadNavigatorIndex(sessionId: sessionId)
            )
            feed.navigatorPresentation = .complete
        }
        // No passive completion for an unknown source, an interrupted owner,
        // empty/error read, or a mixed canonical feed. This is metadata only.
        feed.passiveLocalHistoryCompletion = passiveCompletion.flatMap { receipt in
            guard capturePassiveLocalHistoryCompletion(sessionID: sessionId, visitID: visit) == receipt,
                  !loadedMessages.isEmpty,
                  feed.messages.elementsEqual(loadedMessages, by: {
                      $0.id.utf8.elementsEqual($1.id.utf8)
                  }) else { return nil }
            return receipt
        }
        feeds[sessionId] = feed
        refreshStreamingSessions()
        scheduleMarkdownPrewarm(for: feed.messages)
        if deferNavigator, currentSessionID == sessionId, partsHydrationVisitID == visit, !feed.messages.isEmpty {
            loadOpeningNavigatorInBackground(sessionID: sessionId, canonicalEpoch: navigatorCanonicalEpoch)
        }
        return finishPassiveLocalOpeningIfOwned(
            passiveOpening, read: openingRead, sessionID: sessionId, totalCount: totalCount,
            wasCold: openingWasCold, retainedIDs: retainIDs, canonicalEpoch: navigatorCanonicalEpoch
        )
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
    package func loadOlderFromDatabase(sessionId: String, pageSize: Int = 20,
                                        mayApply: @MainActor () -> Bool = { true }) -> Bool {
        guard mayApply() else { return false }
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
        guard mayApply() else { return false }
        guard !fresh.isEmpty else {
            feed.windowStart = start
            feed.hasMoreMessages = page.hasMore
            feeds[sessionId] = feed
            objectWillChange.send()
            return false
        }
        if sessionId == visibleKey { onWillPrependOlder?() }
        guard mayApply() else { return false }
        objectWillChange.send()
        guard mayApply() else { return false }
        let restored = feed.restoreDetachedStreaming(in: fresh)
        feed.messages = restored + feed.messages
        feed.windowStart = max(0, start - fresh.count)
        feed.hasMoreMessages = page.hasMore
        feed.olderUserMessageCount = dbBridge.userMessageCountBefore(
            sessionId: sessionId,
            index: feed.windowStart ?? 0
        )
        guard mayApply() else { return false }
        feeds[sessionId] = feed
        return true
    }

    /// - Input: ответ сервера.
    /// - Output: локальное сообщение.
    /// - What: маппит роли, части, reasoning и вложенные изображения.
    /// - Dependencies: `MimoMessageResponse`, `Message`, `MessagePartContent`, `ClipboardImage`.
    package nonisolated static func message(from serverMsg: MimoMessageResponse) -> Message {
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
    package func mergeOlderMessages(converted loadedMessages: [Message],
                                    mayApply: @escaping @MainActor () -> Bool = { true }) -> Bool {
        let sessionID = visibleKey, visit = partsHydrationVisitID
        let canCommit: @MainActor () -> Bool = {
            mayApply() && self.partsHydrationVisitID == visit && self.visibleKey.utf8.elementsEqual(sessionID.utf8)
        }
        guard canCommit() else { return false }
        let existingIDs = Set(messages.map(\.id))
        let newMessages = loadedMessages.filter { !existingIDs.contains($0.id) }
        let allServerIDs = Set(loadedMessages.map(\.id))

        guard !newMessages.isEmpty else {
            _ = publishOlderPagination(sessionID: sessionID, hasMore: false, mayApply: canCommit)
            return false
        }

        onWillPrependOlder?()
        guard canCommit() else { return false }
        objectWillChange.send()
        guard canCommit() else { return false }
        var feed = feeds[sessionID] ?? SessionFeed()
        if let start = feed.windowStart {
            feed.windowStart = max(0, start - newMessages.count)
            feed.olderUserMessageCount = dbBridge.userMessageCountBefore(
                sessionId: sessionID,
                index: feed.windowStart ?? 0
            )
        }
        feed.messages = newMessages + feed.messages
        feed.navigatorIndex = UserMessageIndexLogic.merging(
            messages: feed.messages,
            into: feed.navigatorIndex
        )
        let localIDs = Set(feed.messages.map(\.id))
        if allServerIDs.isSubset(of: localIDs) { feed.hasMoreMessages = false }
        guard canCommit() else { return false }
        feeds[sessionID] = feed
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
        let pending = unacknowledgedHistoryIDs(sessionID: visibleKey)
        for message in incoming {
            if let index = feed.messages.firstIndex(where: { $0.id == message.id }) {
                if !pending.contains(message.id), Self.hasDisplayChanges(existing: feed.messages[index], incoming: message) {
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
        feed.passiveLocalHistoryCompletion = nil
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
    package nonisolated static func hasDisplayChanges(existing: Message, incoming: Message) -> Bool {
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
    package func loadHistory(sessionID: String, client: MimoServeClient, useServer: Bool = true,
                             mayApply: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        let visit = partsHydrationVisitID
        let canApply: @MainActor () -> Bool = {
            !Task.isCancelled && mayApply() && self.partsHydrationVisitID == visit
                && self.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true
        }
        guard useServer, canApply(), !isLoadingOlder, hasMoreMessages else { return false }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        guard canApply() else { return false }

        do {
            let requestedLimit = MessageHistoryPaginationLogic.nextLimit(after: currentHistoryLimit)
            let serverMessages = try await client.getMessages(
                sessionID: sessionID,
                limit: requestedLimit
            )
            guard canApply() else { return false }
            guard !serverMessages.isEmpty else {
                _ = publishOlderPagination(sessionID: sessionID, hasMore: false, mayApply: canApply)
                return false
            }
            // Сервер присылает весь хвост целиком: конвертация (с base64
            // картинок) — в фоне, не в тике прокрутки (P1).
            // Ответ сервера и `Message` — `Sendable`-значения (книга, п. 4.2),
            // поэтому пересекают границу задачи без обёртки.
            let converted = await Task.detached(priority: .userInitiated) {
                serverMessages.map { MessageStore.message(from: $0) }
            }.value
            guard canApply() else { return false }
            let loadedNewMessages = mergeOlderMessages(converted: converted, mayApply: canApply)
            let more = loadedNewMessages && MessageHistoryPaginationLogic.hasMore(
                receivedCount: serverMessages.count, requestedLimit: requestedLimit)
            let published = publishOlderPagination(sessionID: sessionID, limit: requestedLimit,
                                                    hasMore: more, mayApply: canApply)
            return published && loadedNewMessages
        } catch {
            _ = publishOlderPagination(sessionID: sessionID, hasMore: false, mayApply: canApply)
            return false
        }
    }

    /// - Input: original page owner, optional requested limit and exact live admission.
    /// - Output: its pagination metadata published together, or no update.
    /// - What: subscribers can synchronously select another chat in objectWillChange.
    /// - Dependencies: captured session feed and a fresh owner check after notification.
    func publishOlderPagination(sessionID: String, limit: Int? = nil, hasMore: Bool,
                                mayApply: @MainActor () -> Bool) -> Bool {
        guard mayApply(), visibleKey.utf8.elementsEqual(sessionID.utf8) else { return false }
        objectWillChange.send()
        guard mayApply(), visibleKey.utf8.elementsEqual(sessionID.utf8) else { return false }
        var feed = feeds[sessionID] ?? SessionFeed()
        if let limit { feed.historyLimit = limit }
        feed.hasMoreMessages = hasMore
        feeds[sessionID] = feed
        return true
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
    package func loadOlderUntilContains(sessionId: String, messageID: String,
                                        mayApply: @MainActor () -> Bool = { true }) -> Bool {
        var pages = 0
        while !(feeds[sessionId]?.messages.contains(where: { $0.id.utf8.elementsEqual(messageID.utf8) }) ?? false) {
            guard mayApply(), pages < ChatWindowLogic.seekPageLimit,
                  feeds[sessionId]?.hasMoreMessages ?? true,
                  loadOlderFromDatabase(sessionId: sessionId, pageSize: ChatWindowLogic.seekPageSize, mayApply: mayApply) else {
                return false
            }
            pages += 1
        }
        return mayApply()
    }

}
