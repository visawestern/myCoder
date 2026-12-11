import SwiftUI
import AppKit

extension ChatPanelView {
    func stopGeneration() {
        stopGeneration(cancelQueued: true)
    }

    func stopGeneration(cancelQueued: Bool) {
        // A running goal wave stops after its current step.
        OrchestratorGoalDispatcher.shared.cancel()
        // The running turn belongs to the chat it was started in; stopping it
        // must abort that session even if the user is reading another one.
        let turnSessionID = messageStore.sessionID(owningMessageID: currentAssistantMessageID ?? "")
            ?? messageStore.currentSessionID
            ?? appState.selectedSession?.id
        currentTask?.cancel()
        currentTask = nil
        // A direct-model turn may be suspended on queued approvals. Deny
        // only this chat's queue; approvals in other chats keep waiting.
        if let sessionID = turnSessionID {
            let pendingIDs = ToolApprovalCenter.shared.pendingApprovals(in: sessionID).map(\.id)
            ToolApprovalCenter.shared.cancelPending(in: sessionID)
            for id in pendingIDs {
                appState.notificationService.remove(id)
            }
            messageStore.setPendingApprovals([:])
        }
        sseClient.disconnect()
        if cancelQueued {
            messageQueue.cancelAll()
            messageQueue.resume()
        }

        if let providerID = activeWebProviderID {
            let projectID = appState.selectedWorkspace?.id
                ?? appState.selectedWorkspace?.path
                ?? "global"
            let chatID = activeWebChatID
                ?? messageStore.currentSessionID
                ?? appState.selectedSession?.id
                ?? "provider-default"
            Task { @MainActor in
                await appState.stopWebGeneration(
                    providerID: providerID,
                    projectID: projectID,
                    chatID: chatID
                )
            }
        }

        if let sessionID = turnSessionID {
            Task {
                try? await appState.mimoClient.abortSession(id: sessionID)
            }
        }

        appState.isLoading = false
        appState.isStreaming = false
        
        if let id = currentAssistantMessageID {
            messageStore.update(id: id) { msg in
                msg.isFinished = true
                msg.isStreaming = false
                if msg.content.isEmpty {
                    msg.content = L.t(AppLocalizationKey.locGenerationStopped)
                }
            }
        }
        
        currentAssistantMessageID = nil
        streamingText = ""
        appState.notificationService.generationStopped()
        appState.scheduleGitRefresh(sessionID: turnSessionID)
        // Явная остановка (кнопка Stop, не force-send новой директивой):
        // процессы сессии убиваются, а не уходят в фон (owner 2026-12-12).
        if cancelQueued, let sessionID = turnSessionID {
            Task { await BackgroundCommandCenter.shared.terminateRunningTasks(sessionID: sessionID) }
        }
        // Отложенные директивы переоцениваются и на остановке: ход завершён,
        // чат свободен — иначе они висят в очереди до следующего хода
        // (owner 2026-12-11: «запусти файл в браузере» не исполнилась).
        reevaluateDeferredExpectedTasks()
    }
    
    /// The user message the navigator should mark as current: resolved from
    /// the persistent row frames against the visible viewport band.
    ///
    /// Input: an optional scroll snapshot (nil = read the bridge).
    /// Output: updates `currentUserMessageID` only when it changes.
    /// Dependencies: `chatRowFrames`, `messageStore.navigatorIndex`.
    func updateCurrentVisibleUserMessage(snapshot: ChatScrollBridge.Snapshot? = nil) {
        let current = snapshot ?? ChatScrollBridge.shared.currentSnapshot()
        guard current.viewportHeight > 0 else { return }
        // Кадры строк — в content-пространстве, поэтому видимая область —
        // это просто [offsetY, offsetY + viewportHeight].
        let visible = CGRect(x: 0, y: current.offsetY, width: 1, height: current.viewportHeight)
        let entries = messageStore.navigatorIndex.isEmpty
            ? UserMessageIndexLogic.entries(fromMessages: displayMessages)
            : messageStore.navigatorIndex
        let resolved = ChatNavigatorLayoutLogic.resolvedCurrentUserMessageID(
            visibleRect: visible,
            frames: chatRowFrames,
            entries: entries,
            isAtBottom: current.isAtBottom
        )
        // Обновляем только при смене сообщения: иначе скролл перестраивал бы
        // навигатор и весь чат на каждом кадре.
        if currentUserMessageID != resolved {
            currentUserMessageID = resolved
        }
    }

    /// Loads one older page and keeps the reader's current question in place.
    /// Without this anchor, prepending rows pushes the visible turn down and
    /// the chat appears to jump to unrelated history.
    func loadOlderMessages(proxy: ScrollViewProxy) {
        guard let sessionID = messageStore.currentSessionID else { return }
        // Стартовый экран без чата не должен подгружать историю.
        guard !messageStore.messages.isEmpty else { return }
        guard !messageStore.isLoadingOlder else { return }  // Prevent cascade
        let before = ChatScrollBridge.shared.currentSnapshot()
        let anchorMessageID = ChatPaginationLogic.visibleAnchor(
            frames: chatRowFrames,
            offsetY: before.offsetY
        )
            ?? currentUserMessageID
            ?? displayMessages.last(where: { $0.role == .user })?.id
        // Первый реально видимый user-row сохраняет позицию. Если на экране
        // только длинный ответ, используем ближайший известный user-row;
        // latest-row всё равно измеряется для следящей прокрутки.
        let countBefore = messageStore.messages.count
        // Запоминаем точку привязки ДО вставки. После подгрузки та же строка
        // уедет вниз ровно на высоту страницы — компенсируем это смещением
        // скролла в том же layout-проходе, без отдельного `scrollTo`.
        if let anchorMessageID, let frame = chatRowFrames[anchorMessageID] {
            pendingPaginationAnchor = PaginationAnchor(
                messageID: anchorMessageID,
                oldMinY: frame.minY,
                oldOffset: before.offsetY
            )
        } else {
            pendingPaginationAnchor = nil
        }

        Task {
            canLoadOlderMessages = false
            _ = await messageStore.loadHistory(
                sessionID: sessionID,
                client: appState.mimoClient,
                useServer: appState.serverConnected)
            // Сервер мог не дать страницу: локальный чат, обрыв, пустой ответ
            // или `loadHistory` вышел сразу при отключённом сервере. Раньше
            // локальная подкачка запускалась только при `hasMoreMessages ==
            // false`, поэтому кнопка «Загрузка старых сообщений» залипала
            // навсегда (owner bug 2026-12-05). Проверяем факт прироста строк,
            // а не флаг.
            let serverAdded = messageStore.messages.count > countBefore
            if !serverAdded {
                await MainActor.run { _ = messageStore.loadOlderFromDatabase(sessionId: sessionID) }
            }
            await MainActor.run {
                canLoadOlderMessages = messageStore.hasMoreMessages
                // Страница не добавилась — якорь не сдвинется, снимаем его,
                // иначе он навсегда заблокирует prefetch.
                if messageStore.messages.count == countBefore {
                    pendingPaginationAnchor = nil
                }
                // Директива владельца (2026-12-11): fallback-скролл к якорю
                // УДАЛЁН — асинхронная загрузка никогда не тянет вьюпорт;
                // тянет только кнопка «вниз». Якорь потребят кадры следом.
            }
        }
    }

    // MARK: - Navigator jump (whole-session list)

    /// Jump to a message chosen in the navigator.
    ///
    /// If the row is already materialised it scrolls instantly. Otherwise the
    /// database returns a window around the target, so even the FIRST message
    /// of a 10k-message chat opens in one query instead of paging through
    /// hundreds of pages. No animation is used: animating a multi-thousand-
    /// point jump forces SwiftUI to lay out every intermediate row and is what
    /// made the navigator "rush" before.
    ///
    /// - Parameters:
    ///   - messageID: target message id.
    ///   - proxy: chat scroll proxy.
    func jumpToNavigatorMessage(_ messageID: String, proxy: ScrollViewProxy) {
        // A jump is an explicit navigation act: never let the auto-scroll or
        // prefetch yank the reader while the target window is being laid out.
        if messageStore.messages.contains(where: { $0.id == messageID }) {
            revealNavigatorMessage(messageID, proxy: proxy)
            return
        }
        guard let sessionID = messageStore.currentSessionID else { return }
        isNavigatorJumpInFlight = true
        Task { @MainActor in
            var loaded = messageStore.jumpToMessage(
                sessionId: sessionID,
                messageID: messageID
            )
            if !loaded {
                // Server-only history: the local window query found nothing.
                loaded = await loadOlderPagesUntil(
                    sessionID: sessionID,
                    messageID: messageID
                )
            }
            guard loaded else {
                isNavigatorJumpInFlight = false
                return
            }
            revealNavigatorMessage(messageID, proxy: proxy)
            // One layout beat for LazyVStack to materialise the target row.
            try? await Task.sleep(nanoseconds: 120_000_000)
            revealNavigatorMessage(messageID, proxy: proxy)
            isNavigatorJumpInFlight = false
        }
    }

    /// Scroll to one message without animation and mark it active immediately.
    ///
    /// - Parameters:
    ///   - messageID: target id.
    ///   - proxy: chat scroll proxy.
    func revealNavigatorMessage(_ messageID: String, proxy: ScrollViewProxy) {
        currentUserMessageID = messageID
        DispatchQueue.main.async {
            guard messageStore.messages.contains(where: { $0.id == messageID }) else {
                return
            }
            proxy.scrollTo(messageID, anchor: .top)
        }
    }

    /// Append one newer page below a middle window.
    ///
    /// - Parameter pageSize: rows to append (default 20).
    func loadNewerMessages(pageSize: Int = 20) {
        guard !isLoadingNewerMessages,
              let sessionID = messageStore.currentSessionID else { return }
        isLoadingNewerMessages = true
        Task { @MainActor in
            defer { isLoadingNewerMessages = false }
            _ = messageStore.loadNewerFromDatabase(
                sessionId: sessionID,
                pageSize: pageSize
            )
        }
    }

    /// Replace a middle window with the newest tail (scroll-to-bottom button).
    ///
    /// - Parameter proxy: chat scroll proxy.
    func jumpToLatest(proxy: ScrollViewProxy) {
        guard let sessionID = messageStore.currentSessionID else { return }
        isNavigatorJumpInFlight = true
        messageStore.resetToTail(
            sessionId: sessionID,
            limit: MessageHistoryPaginationLogic.initialLimit
        )
        // Кнопка уже вызвала activateTailFollow(); повторяем после resetToTail
        // на случай прямого вызова: активное сообщение — последнее в хвосте.
        activateTailFollow()
        DispatchQueue.main.async {
            proxy.scrollTo(ChatScrollLogic.bottomAnchorID, anchor: .bottom)
            isNavigatorJumpInFlight = false
        }
    }

    /// Fallback for server-only history: page older rows until the target is
    /// in the feed. Bounded so a stale request can never loop forever.
    ///
    /// - Parameters:
    ///   - sessionID: chat session id.
    ///   - messageID: target message id.
    /// - Returns: true when the message is loaded.
    func loadOlderPagesUntil(sessionID: String, messageID: String) async -> Bool {
        var attempts = 0
        while !messageStore.messages.contains(where: { $0.id == messageID }) {
            guard messageStore.hasMoreMessages, attempts < 200 else { return false }
            attempts += 1
            let countBefore = messageStore.messages.count
            _ = await messageStore.loadHistory(
                sessionID: sessionID,
                client: appState.mimoClient,
                useServer: appState.serverConnected
            )
            // Страница не пришла (локальный чат/обрыв/пустой ответ) — идём в
            // локальную БД по индексу первой строки, а не ждём флаг.
            if messageStore.messages.count == countBefore {
                let loaded = messageStore.loadOlderFromDatabase(sessionId: sessionID)
                if !loaded { return false }
            }
            guard messageStore.currentSessionID == sessionID else { return false }
        }
        return true
    }

    func loadMessageIntoComposer(_ message: Message) {
        let draft = MessageEditLogic.draft(from: message)
        messageText = draft.text
        attachmentStore.replaceImages(draft.images)
        attachmentStore.replaceFiles(draft.files)
    }

    func resendMessage(_ message: Message) {
        guard MessageEditLogic.canResend(message) else { return }
        let draft = MessageEditLogic.draft(from: message)
        guard MessageSendValidation.canSend(
            text: draft.text,
            images: draft.images,
            files: draft.files
        ) else { return }

        if appState.isLoading {
            messageQueue.enqueue(
                text: draft.text,
                files: draft.files,
                images: draft.images,
                type: MessageType(from: appState.agentMode),
                sessionID: messageStore.currentSessionID ?? appState.selectedSession?.id
            )
            return
        }

        // Tracked in `currentTask` so Stop cancels a resend too (audit
        // 2026-12-11, F11).
        currentTask = Task {
            await sendDirectly(
                text: draft.text,
                files: draft.files,
                images: draft.images,
                sessionID: messageStore.currentSessionID ?? appState.selectedSession?.id
            )
        }
    }
}
