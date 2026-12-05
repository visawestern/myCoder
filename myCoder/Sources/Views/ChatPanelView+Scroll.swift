import SwiftUI
import AppKit

extension ChatPanelView {
    /// Прокрутка чата: только явные переходы к нужному сообщению.
    ///
    /// Раньше здесь жило авто-прикрепление («pin к низу»): ответ модели,
    /// стриминговые чанки и рост документа тянули ленту назад, и пользователь
    /// не мог уехать колесом вверх — чат возвращал позицию раз за разом
    /// (owner report 2026-12-03: «едет вверх, но откатывает назад», «со
    /// второго сообщения вверх не подняться никак»). Любая авто-прокрутка
    /// удалена: положение меняется только по явному запросу — открытие чата,
    /// переход к сообщению из навигатора, кнопка «вниз», фокус из уведомления.
    /// Поле `isChatBottomVisible` осталось as read-only состоянием для кнопки
    /// и для прунинга в `MessageStore`, но на позицию скролла больше не влияет.

    /// Applies a scroll snapshot to the view state. Never moves the scroll
    /// position: it only refreshes derived state (at-bottom flag, the visible
    /// user message) and triggers pagination prefetch.
    ///
    /// Позиция скролла приходит одним AppKit-наблюдателем. В состоянии
    /// обновляем только изменившиеся производные значения — иначе каждое
    /// колесо перестраивало бы весь чат (прежние GeometryReader-preferences
    /// делали именно это).
    func applyScrollSnapshot(_ snapshot: ChatScrollBridge.Snapshot,
                                     proxy: ScrollViewProxy) {
        guard snapshot.viewportHeight > 0 else { return }
        chatViewportHeight = snapshot.viewportHeight
        // «Прижат» — только для кнопки «вниз» и прунинга в `MessageStore`.
        // На позицию скролла этот флаг больше не влияет: авто-прикрепления
        // удалены (owner directive 2026-12-03).
        if isChatBottomVisible != snapshot.isAtBottom {
            isChatBottomVisible = snapshot.isAtBottom
            messageStore.isPinnedToBottom = snapshot.isAtBottom
        }
        updateCurrentVisibleUserMessage(snapshot: snapshot)
        // Подгрузка начинается заранее, за экран до верха: к моменту, когда
        // читатель дойдёт до края, страница уже в памяти.
        if !isNavigatorJumpInFlight,
           ChatPaginationLogic.shouldPrefetch(offsetY: snapshot.offsetY,
                                              viewportHeight: snapshot.viewportHeight),
           messageStore.hasMoreMessages,
           canLoadOlderMessages,
           !messageStore.isLoadingOlder,
           pendingPaginationAnchor == nil {
            loadOlderMessages(proxy: proxy)
        }
        // After a navigator jump the feed can be a middle window: fill the
        // newer direction too, otherwise the chat dead-ends at the window edge.
        if !isNavigatorJumpInFlight,
           messageStore.hasNewerMessages,
           !isLoadingNewerMessages,
           ChatPaginationLogic.shouldPrefetchNewer(
               offsetY: snapshot.offsetY,
               viewportHeight: snapshot.viewportHeight,
               maxOffsetY: snapshot.maxOffsetY
           ) {
            loadNewerMessages()
        }
    }

    /// Кадры пользовательских строк в content-пространстве. Меняются только
    /// при изменении контента; здесь же компенсируется вставка страницы
    /// истории, чтобы вьюпорт не прыгал.
    func handleUserRowFrames(_ value: [String: CGRect]) {
        let validIDs = Set(displayMessages.map(\.id))

        // A prepended page moves every remembered row down by the same delta.
        // Prefer the dedicated anchor; if it was recycled, any row measured in
        // both passes reveals the same shift. Without a pending anchor this is
        // ordinary content growth, so nothing is shifted globally.
        if let pending = pendingPaginationAnchor {
            var shift: CGFloat?
            if let newFrame = value[pending.messageID] {
                let delta = newFrame.minY - pending.oldMinY
                if abs(delta) > 0.5 { shift = delta }
            }
            if shift == nil {
                shift = ChatNavigatorLayoutLogic.shift(from: chatRowFrames, reported: value)
            }
            if let shift {
                // Компенсация вставки страницы истории: без неё вьюпорт
                // прыгает, потому что все строки сдвинулись вниз. Это не
                // авто-прикрепление к низу — позиция остаётся там, где читал
                // пользователь, просто ей возвращается тот же якорь.
                chatRowFrames = ChatNavigatorLayoutLogic.shifted(chatRowFrames, by: shift)
                let snapshot = ChatScrollBridge.shared.currentSnapshot()
                let target = ChatPaginationLogic.preservedOffset(
                    oldOffset: pending.oldOffset,
                    anchorShift: shift,
                    maxOffset: snapshot.maxOffsetY
                )
                ChatScrollBridge.shared.setOffset(target)
                pendingPaginationAnchor = nil
            }
        }

        // Merge, never replace: LazyVStack stops reporting off-screen rows and
        // the navigator must still know where they are.
        let merged = ChatNavigatorLayoutLogic.merged(
            stored: chatRowFrames,
            reported: value,
            validIDs: validIDs
        )
        if merged != chatRowFrames {
            chatRowFrames = merged
        }

        // Замер последней строки нужен только навигатору (кадры строк).
        // Прокрутка считает цель по ЖИВОЙ высоте документа: этот замер
        // устаревает, когда LazyVStack разматериаловывает дальние строки, и
        // тогда `latestContentBottom` указывает на старое сообщение — чат
        // считал читателя «прижатым» у него и стягивал обратно вниз (owner
        // report 2026-12-03: колесом вверх не уйти ни на пиксель).
        // Замер последней строки нужен только навигатору (кадры строк). Рост
        // контента НЕ двигает скролл: авто-прикрепление удалено полностью
        // (owner directive 2026-12-03).
        if let latestID = displayMessages.last?.id, let frame = value[latestID] {
            latestContentBottom = frame.maxY
        }
        updateCurrentVisibleUserMessage()
    }

    /// Watches the user's wheel scrolling in this window. The events are only
    /// counted for the diagnostics API (`wheelEventsObserved`) — the chat no
    /// longer auto-scrolls, so there is no auto-follow to suppress anymore
    /// (owner directive 2026-12-03: remove all auto-attachment from the chat).
    func installScrollWheelMonitor() {
        guard scrollEventMonitor == nil else { return }
        scrollEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            ChatScrollBridge.shared.noteWheelEvent()
            return event
        }
        ChatScrollBridge.shared.noteScrollMonitorInstalled()
    }

    func removeScrollWheelMonitor() {
        if let monitor = scrollEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        scrollEventMonitor = nil
    }

    /// Keeps the visible message and the persisted draft in sync with the
    /// session the chat is now showing.
    func handleSessionChange(_ newID: String?, proxy: ScrollViewProxy) {
        guard ChatScrollLogic.shouldScrollOnSessionChange(
            oldSessionID: scrolledSessionID,
            newSessionID: newID
        ) else { return }
        scrolledSessionID = newID
        // Frames belong to the previous chat's content. Keeping them would
        // resolve a highlight against the wrong rows for one layout pass.
        chatRowFrames = [:]
        // Замеры низа/диапазона тоже относятся к прошлому чату: со старым
        // latestContentBottom первый снапшот новой сессии считал pin по чужой
        // геометрии и мог прокрутить ленту в случайное место.
        latestContentBottom = 0
        currentUserMessageID = nil
        DispatchQueue.main.async {
            proxy.scrollTo(ChatScrollLogic.bottomAnchorID, anchor: .bottom)
        }
        loadDraft(for: newID)
    }

    /// Debounced draft persistence: typing must not write on every keystroke.
    func scheduleDraftSave(_ newText: String) {
        draftSaveTask?.cancel()
        draftSaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000) // 0.5s debounce
            guard !Task.isCancelled else { return }
            await MainActor.run {
                saveDraft(newText)
            }
        }
    }

    func scrollToBottomOnAppear(proxy: ScrollViewProxy) {
        guard ChatScrollLogic.shouldScrollOnSessionChange(
            oldSessionID: scrolledSessionID,
            newSessionID: messageStore.currentSessionID
        ) else { return }
        scrolledSessionID = messageStore.currentSessionID
        DispatchQueue.main.async {
            proxy.scrollTo(ChatScrollLogic.bottomAnchorID, anchor: .bottom)
        }
    }


    // MARK: - Notification focus (open the exact tool-call message)

    /// Applies a pending "show this message" request once its chat is loaded.
    /// The target may sit before the loaded tail; in that case older pages are
    /// fetched first instead of silently doing nothing.
    func applyPendingMessageFocus(proxy: ScrollViewProxy) {
        guard let request = appState.messageFocusRequest else { return }
        guard MessageFocusLogic.applies(request, to: messageStore.currentSessionID) else { return }
        guard !messageStore.isLoadingMessages else { return }

        if MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) {
            revealFocusedMessage(request, proxy: proxy)
            return
        }
        guard messageStore.hasMoreMessages else {
            appState.clearMessageFocus(id: request.id)
            appState.shellActionNotice = "This tool call is no longer in the chat history."
            appState.shellActionNoticeTone = .error
            return
        }
        loadOlderPagesForFocus(request, proxy: proxy)
    }

    func revealFocusedMessage(_ request: MessageFocusRequest, proxy: ScrollViewProxy) {
        appState.clearMessageFocus(id: request.id)
        highlightedMessageID = request.messageID
        highlightClearTask?.cancel()
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            if highlightedMessageID == request.messageID {
                highlightedMessageID = nil
            }
        }
        // LazyVStack needs a beat to lay the target row out; retry a few
        // times instead of scrolling once into an empty slot.
        for delay in [0.05, 0.25, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard messageStore.currentSessionID == request.sessionID,
                      MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) else {
                    return
                }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(request.messageID, anchor: .center)
                }
            }
        }
    }

    func loadOlderPagesForFocus(_ request: MessageFocusRequest, proxy: ScrollViewProxy) {
        guard focusLoadingTask == nil else { return }
        focusLoadingTask = Task { @MainActor in
            defer { focusLoadingTask = nil }
            guard let sessionID = messageStore.currentSessionID else { return }
            var attempts = 0
            while MessageFocusLogic.shouldLoadOlderPage(
                messageID: request.messageID,
                messages: messageStore.messages,
                hasMoreMessages: messageStore.hasMoreMessages,
                attempts: attempts
            ) {
                attempts += 1
                let countBefore = messageStore.messages.count
                _ = await messageStore.loadHistory(
                    sessionID: sessionID,
                    client: appState.mimoClient,
                    useServer: appState.serverConnected)
                // Local/auto-free chats have no server history; page the local
                // store exactly like "Load earlier messages" does. Решаем по
                // приросту строк, иначе выход `loadHistory` без изменения
                // флага оставлял поиск без локальной страницы.
                if messageStore.messages.count == countBefore {
                    let loadedPage = messageStore.loadOlderFromDatabase(sessionId: sessionID)
                    if !loadedPage { break }
                }
                guard messageStore.currentSessionID == sessionID else { return }
            }
            guard MessageFocusLogic.applies(request, to: messageStore.currentSessionID),
                  MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) else {
                appState.clearMessageFocus(id: request.id)
                appState.shellActionNotice = "This tool call is no longer in the chat history."
                appState.shellActionNoticeTone = .error
                return
            }
            revealFocusedMessage(request, proxy: proxy)
        }
    }

    func handleSelectedSessionChange(_ newSessionID: String?) {
        guard let sessionID = newSessionID else {
            // Detach, do not clear: a model turn started in another chat keeps
            // streaming into its own feed and must survive "no chat selected".
            messageStore.detach()
            messageText = ""
            attachmentStore.clear()
            stashedComposerDraft = nil
            restoreStashedDraftAfterSend = false
            composerHoldsQueuedMessage = false
            // M1: no chat selected → the composer shows the project default
            // routing and an empty journal, not the previous chat's state.
            reloadModelRouting()
            return
        }
        // M1: routing configuration and executed-route journal are per chat.
        reloadModelRouting()
        prepareMarkdownPrewarmProfile()
        if SessionReloadLogic.shouldReloadMessages(
            hasCachedMessages: messageStore.hasLoadedMessages(sessionID: sessionID)
        ) {
            loadSessionMessages(sessionID: sessionID)
        } else {
            // The chat is already in memory: show it immediately. Re-reading it
            // from the database would replace chunks of a turn that is still
            // streaming into this chat.
            messageStore.currentSessionID = sessionID
        }
        // User directive 2026-09-09: moving to another chat/project surfaces
        // THAT chat's pooled webview ("another tab of the same site") when one
        // exists; otherwise the panel keeps showing whatever it showed.
        let projectID = appState.selectedWorkspace?.id
            ?? appState.selectedWorkspace?.path ?? "global"
        appState.showPanelForChatIfPooled(projectID: projectID, chatID: sessionID)
    }

    /// Prewarming only pays off when it uses exactly the render profile of the
    /// visible rows (scaled font, theme, code settings). A fixed 14 pt / stale
    /// theme produced entries the renderer never asked for, so it looked like
    /// a cache but every row still rebuilt.
    func prepareMarkdownPrewarmProfile() {
        messageStore.markdownPrewarmProjectRoot = appState.toolWorkingDirectory
        messageStore.markdownPrewarmFontSize = InterfaceTypography.scaled(
            14,
            scale: appState.settings.zoom.fontScale
        )
        messageStore.markdownPrewarmTextColor = Color.mimo.textPrimary
        messageStore.markdownPrewarmCodeSettings = CodeDisplaySettings(settings: appState.settings)
        messageStore.markdownPrewarmIsLightInterface = Color.mimo.isLightTheme
    }

    func handleLoadedSessionChange(_ sessionID: String?) {
        if let sessionID {
            reattachPendingApprovals(sessionID: sessionID)
        }
        flushPendingSpecNodePrompt()
    }

    func handleViewAppear() {
        ChatPasteCoordinator.shared.register(store: attachmentStore) { text in
            if messageText.isEmpty {
                messageText = text
            } else {
                messageText += text
            }
        }
        messageQueue.setOnProcess { queued in
            Task {
                await self.sendDirectly(
                    text: queued.text,
                    files: queued.files,
                    images: queued.images,
                    agentModeOverride: queued.type.toAgentMode,
                    sessionID: queued.sessionID
                )
            }
        }
        if let sessionID = appState.selectedSession?.id {
            previousSessionID = sessionID
            prepareMarkdownPrewarmProfile()
            loadSessionMessages(sessionID: sessionID)
        }
        // M1: the panel can appear with a chat already selected (launch,
        // window reopen) — load that chat's routing config and journal.
        reloadModelRouting()
        // The model that is selected when the panel appears is the baseline
        // for the next switch: the notice names the model the chat came from.
        lastSelectedModel = appState.effectiveSelectedModel()
        flushPendingSpecNodePrompt()
        syncBackgroundActivity()
    }
}
