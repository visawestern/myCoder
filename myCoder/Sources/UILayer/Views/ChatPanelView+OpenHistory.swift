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
        appState.environment.expectedTasks.load(sessionID: sessionID)

        let historyOpening = SessionHistorySourceLogic.Opening(
            sessionID: sessionID, serverConnected: appState.serverConnected)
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
            await historyOpening.read(
                isCurrent: { ownsOpeningHistory(openingID, sessionID: sessionID) },
                local: { chat, limit in
                    applyLocalHistory(sessionID: chat, limit: limit)
                    finishOpeningHistory(sessionID: chat)
                },
                server: { chat, limit in
                    await openServerHistory(
                        sessionID: chat, openingID: openingID, client: client, providerID: providerID,
                        limit: limit
                    )
                }
            )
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

    /// - Input: сессия, её запрос, клиент и провайдер, лимит начального хвоста.
    /// - Output: local-first показ c результатом лишь актуального server sync.
    /// - What: читает кеш без перезаписи lite-строк и ждёт сеть только
    ///   там, где история действительно отсутствует. Маркер полной загрузки
    ///   остаётся на этапе окончания синхронизации, как прежде.
    /// - Dependencies: CachedOpeningHistory, mergeLatestMessages, finishOpeningHistory.
    private func openServerHistory(sessionID: String, openingID: UUID,
                                   client: MimoServeClient, providerID: String, limit: Int) async {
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
        let original = messageStore.messages
        let cachedWindowStart = messageStore.windowStart
        let originalSteps = appState.currentSteps
        let originalSelections = historySelections
        let canRestoreSelections = canRestoreHistorySelections
        let remote = try? await client.getMessages(sessionID: sessionID, limit: limit)
        guard ownsOpeningHistory(openingID, sessionID: sessionID) else { return }
        defer { finishOpeningHistory(sessionID: sessionID) }
        guard appState.mimoClient === client, appState.selectedProviderID == providerID,
              !messageStore.streamingSessionIDs.contains(sessionID), !visibleSessionIsStreaming,
              messageStore.windowStart == cachedWindowStart, !messageStore.hasNewerMessages else { return }

        let received = ChatWindowLogic.openingTail(remote ?? [])
        guard !received.isEmpty else {
            if original.isEmpty, messageStore.messages.isEmpty { applyLocalHistory(sessionID: sessionID, limit: limit) }
            return
        }
        if original.isEmpty {
            guard messageStore.messages.isEmpty else { return }
            applyOpeningServerPage(received, limit: limit)
        } else {
            guard !appState.isLoading, !visibleSessionIsStreaming,
                  messageStore.refreshCachedOpeningHistory(from: received, original: original, sessionID: sessionID)
            else { return }
        }
        // A freshly rendered cache can already be edited while GET is in
        // flight. Preserve a local plan or any current composer/route choice.
        if originalSteps.elementsEqual(appState.currentSteps, by: {
            $0.id == $1.id && $0.title == $1.title && $0.status == $1.status
        }) {
            appState.applySessionPlan(from: received)
        }
        if canRestoreSelections, canRestoreHistorySelections, originalSelections == historySelections,
           let selections = SessionSendLogic.restoreSelections(from: received) {
            appState.applySendSelections(selections)
        }
    }

    private var historySelections: SessionSendSelections {
        SessionSendSelections(agentMode: appState.agentMode, providerID: appState.selectedProviderID,
                              modelID: appState.selectedModel, variant: appState.selectedVariant)
    }

    private var canRestoreHistorySelections: Bool {
        !appState.isLoading && !visibleSessionIsStreaming && queuedEditSessionID == nil && messageText.isEmpty
            && attachmentStore.attachedFiles.isEmpty && attachmentStore.attachedImages.isEmpty
    }

    /// - Input: id сессии и предел первой страницы.
    /// - Output: локальная история на прежнем пути загрузки.
    /// - What: сохраняет существующее восстановление при пустом серверном кеше
    ///   и диагностический замер обычного локального чата.
    /// - Dependencies: MessageStore.loadFromDatabase, MyCoderAPIServer.appendLog.
    private func applyLocalHistory(sessionID: String, limit: Int) {
        let started = Date()
        messageStore.loadFromDatabase(sessionId: sessionID, limit: limit)
        let elapsed = Int(Date().timeIntervalSince(started) * 1000)
        MyCoderAPIServer.appendLog("⏱ open chat from DB: \(messageStore.messages.count) msgs in \(elapsed) ms, id=\(sessionID)")
    }

    /// - Input: первая серверная страница и запрошенный предел для чата без локального хвоста.
    /// - Output: серверная история и состояние окна.
    /// - What: прежний авторитетный путь при пустом кеше.
    /// - Dependencies: mergeLatestMessages, MessageHistoryPaginationLogic.
    private func applyOpeningServerPage(_ received: [MimoMessageResponse], limit: Int) {
        messageStore.mergeLatestMessages(from: received)
        messageStore.currentHistoryLimit = max(messageStore.messages.count, limit)
        messageStore.hasMoreMessages = MessageHistoryPaginationLogic.hasMore(
            receivedCount: received.count, requestedLimit: limit)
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
