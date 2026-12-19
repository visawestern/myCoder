import SwiftUI

extension ChatPanelView {
    /// - Input: id выбранного сохранённого чата.
    /// - Output: история публикуется в ленту того же запроса.
    /// - What: локальные чаты читаются как раньше; для серверного чата
    ///   сохранённые строки видны до ответа существующего MiMo HTTP API.
    /// - Dependencies: CachedOpeningHistory, MimoServeClient, MessageStore.
    package func loadSessionMessages(sessionID: String) {
        messageStore.cancelOpeningHistory()
        let isSameSessionRefresh = messageStore.currentSessionID == sessionID && !messageStore.messages.isEmpty
        if !isSameSessionRefresh {
            messageStore.detach()
            messageStore.currentSessionID = sessionID
            chatRowFrames = [:]
            currentUserMessageID = nil
        }
        let openingID = UUID()
        messageStore.openingHistoryID = openingID
        messageStore.loadingSessionID = sessionID
        ExpectedTaskStore.shared.load(sessionID: sessionID)

        let asksServer = SessionHistorySourceLogic.asksServer(sessionID: sessionID, serverConnected: appState.serverConnected)
        let client = appState.mimoClient
        let providerID = appState.selectedProviderID
        messageStore.openingHistory = Task { @MainActor in
            defer {
                if messageStore.openingHistoryID == openingID {
                    messageStore.openingHistoryID = nil
                    messageStore.openingHistory = nil
                    messageStore.loadingSessionID = nil
                }
            }
            appState.scheduleGitRefresh(sessionID: sessionID)
            guard ownsOpeningHistory(openingID, sessionID: sessionID) else { return }
            if asksServer {
                await openServerHistory(sessionID: sessionID, openingID: openingID, client: client, providerID: providerID)
            } else {
                applyLocalHistory(sessionID: sessionID)
                finishOpeningHistory(sessionID: sessionID)
            }
        }
    }

    /// - Input: id запроса и сессии.
    /// - Output: true, если задача всё ещё владеет видимым чатом.
    /// - What: проверяет и повторный заход A→B→A, и явную отмену Task.
    /// - Dependencies: MessageStore.openingHistoryID, Task.isCancelled.
    private func ownsOpeningHistory(_ openingID: UUID, sessionID: String) -> Bool {
        !Task.isCancelled && messageStore.openingHistoryID == openingID
            && messageStore.currentSessionID == sessionID && appState.selectedSession?.id == sessionID
    }

    /// - Input: сессия, её запрос, захваченный клиент и провайдер.
    /// - Output: local-first показ c результатом лишь актуального server sync.
    /// - What: читает кеш без перезаписи lite-строк и ждёт сеть только
    ///   там, где история действительно отсутствует. Маркер полной загрузки
    ///   остаётся на этапе окончания синхронизации, как прежде.
    /// - Dependencies: CachedOpeningHistory, mergeLatestMessages, finishOpeningHistory.
    private func openServerHistory(sessionID: String, openingID: UUID,
                                   client: MimoServeClient, providerID: String) async {
        if messageStore.messages.isEmpty {
            let bridge = messageStore.dbBridge
            let read = Task.detached(priority: .userInitiated) { () -> CachedOpeningHistory? in
                guard !Task.isCancelled else { return nil }
                return CachedOpeningHistory.read(for: sessionID, bridge: bridge)
            }
            let cached = await withTaskCancellationHandler {
                await read.value
            } onCancel: {
                read.cancel()
            }
            guard ownsOpeningHistory(openingID, sessionID: sessionID) else { return }
            if let cached {
                messageStore.displayCachedOpeningHistory(cached, sessionID: sessionID)
            }
        }
        guard appState.mimoClient === client, appState.selectedProviderID == providerID,
              !messageStore.streamingSessionIDs.contains(sessionID), !visibleSessionIsStreaming else {
            finishOpeningHistory(sessionID: sessionID)
            return
        }
        let initialIDs = messageStore.messages.map(\.id)
        let cachedWindowStart = messageStore.windowStart
        let remote = try? await client.getMessages(sessionID: sessionID, limit: ChatWindowLogic.initialTail)
        guard ownsOpeningHistory(openingID, sessionID: sessionID) else { return }
        defer { finishOpeningHistory(sessionID: sessionID) }
        guard appState.mimoClient === client, appState.selectedProviderID == providerID,
              !messageStore.streamingSessionIDs.contains(sessionID), !visibleSessionIsStreaming,
              messageStore.windowStart == cachedWindowStart, !messageStore.hasNewerMessages else { return }

        let received = ChatWindowLogic.openingTail(remote ?? [])
        if initialIDs.isEmpty {
            guard messageStore.messages.isEmpty else { return }
            if received.isEmpty { applyLocalHistory(sessionID: sessionID) }
            else { applyOpeningServerPage(received) }
        } else if !appState.isLoading && !appState.isStreaming {
            appendUnambiguousServerTail(received, initialIDs: initialIDs)
        }
    }

    /// - Input: id сессии.
    /// - Output: локальная история на прежнем пути загрузки.
    /// - What: сохраняет существующее восстановление при пустом серверном кеше
    ///   и диагностический замер обычного локального чата.
    /// - Dependencies: MessageStore.loadFromDatabase, MyCoderAPIServer.appendLog.
    private func applyLocalHistory(sessionID: String) {
        let started = Date()
        messageStore.loadFromDatabase(sessionId: sessionID, limit: ChatWindowLogic.initialTail)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        MyCoderAPIServer.appendLog("⏱ open chat from DB: \(messageStore.messages.count) msgs in \(elapsed) ms, id=\(sessionID)")
    }

    /// - Input: первая серверная страница для чата без локального хвоста.
    /// - Output: серверная история, настройки и состояние окна.
    /// - What: прежний авторитетный путь при пустом кеше.
    /// - Dependencies: SessionSendLogic, mergeLatestMessages, MessageHistoryPaginationLogic.
    private func applyOpeningServerPage(_ received: [MimoMessageResponse]) {
        appState.applySessionPlan(from: received)
        if let selections = SessionSendLogic.restoreSelections(from: received) {
            appState.applySendSelections(selections)
        }
        messageStore.mergeLatestMessages(from: received)
        messageStore.currentHistoryLimit = max(messageStore.messages.count, ChatWindowLogic.initialTail)
        messageStore.hasMoreMessages = MessageHistoryPaginationLogic.hasMore(
            receivedCount: received.count, requestedLimit: ChatWindowLogic.initialTail)
    }

    /// - Input: серверный хвост и порядок снимка на старте запроса.
    /// - Output: только однозначно более новые строки после общей границы.
    /// - What: не передаёт в существующий merge строки уже открытого кеша;
    ///   не перезаписывает сохранённые части, план или выбор провайдера.
    /// - Dependencies: CachedOpeningHistorySync, mergeLatestMessages.
    private func appendUnambiguousServerTail(_ received: [MimoMessageResponse], initialIDs: [String]) {
        let stableIDs = received.compactMap { $0.info?.id }
        guard stableIDs.count == received.count,
              let overlap = CachedOpeningHistorySync.overlappingPrefixCount(
                original: initialIDs, current: messageStore.messages.map(\.id), remote: stableIDs) else { return }
        let hasOlder = messageStore.hasMoreMessages || received.count == ChatWindowLogic.initialTail
        messageStore.mergeLatestMessages(from: Array(received.dropFirst(overlap)))
        messageStore.currentHistoryLimit = max(messageStore.messages.count, ChatWindowLogic.initialTail)
        messageStore.hasMoreMessages = hasOlder
    }

    /// - Input: id всё ещё открытой сессии.
    /// - Output: подтверждения восстановлены; ранее ожидавший промпт может уйти.
    /// - What: сохраняет порядок загрузки и маркера готовности прежнего пути.
    /// - Dependencies: reattachPendingApprovals, flushPendingSpecNodePrompt.
    private func finishOpeningHistory(sessionID: String) {
        reattachPendingApprovals(sessionID: sessionID)
        messageStore.loadingSessionID = nil
        messageStore.loadedSessionID = sessionID
        flushPendingSpecNodePrompt()
    }
}
