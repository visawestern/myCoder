import SwiftUI
import AppKit

extension ChatPanelView {
    /// Прокрутка чата: явные переходы плюс «прилипание» к низу.
    ///
    /// Правило владельца: автопрокрутка включена, пока не видна кнопка
    /// «вниз»; любое движение вверх (колесо мыши или ползунок, хоть на
    /// миллиметр) её выключает; возврат в самый низ включает снова.
    /// Рост контента follow НЕ выключает — иначе кнопка мигала бы
    /// посреди стрима. Поле `isChatBottomVisible` — latch этого правила
    /// (true = follow включён, кнопки нет), заодно пин для прунинга.

    /// Applies a scroll snapshot to the view state: updates the follow latch
    /// (кнопка «вниз» ⇔ follow выключен), докручивает к низу при включённом
    /// follow и триггерит подгрузку страниц. Явные переходы (навигатор,
    /// кнопка) идут через свои пути и follow не трогают, пока не доедут.
    ///
    /// Позиция скролла приходит одним AppKit-наблюдателем. В состоянии
    /// обновляем только изменившиеся производные значения — иначе каждое
    /// колесо перестраивало бы весь чат (прежние GeometryReader-preferences
    /// делали именно это).
    func applyScrollSnapshot(_ snapshot: ChatScrollBridge.Snapshot,
                                     proxy: ScrollViewProxy) {
        guard snapshot.viewportHeight > 0 else { return }
        chatViewportHeight = snapshot.viewportHeight
        // Latch следования: сдвиг вверх (колесо/ползунок хоть на миллиметр)
        // выключает follow и показывает кнопку; возврат в самый низ
        // включает снова. Рост контента latch не трогает.
        let following = ChatScrollLogic.followingTail(
            previousOffsetY: lastScrollOffsetY,
            currentOffsetY: snapshot.offsetY,
            isAtBottom: snapshot.isAtBottom,
            wasFollowing: isChatBottomVisible)
        lastScrollOffsetY = snapshot.offsetY
        if isChatBottomVisible != following {
            isChatBottomVisible = following
            messageStore.isPinnedToBottom = following
        }
        // Директива владельца (2026-12-11): лента сама НЕ тянется никогда —
        // ни компенсацией, ни follow-подтяжкой при стриме. Latch выше только
        // показывает/прячет кнопку; тянет исключительно её нажатие.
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

    /// Кнопка «вниз» в правом нижнем углу (вынесена из ChatPanelView.swift
    /// ради лимита 600 строк файла).
    /// - Input: proxy скролла ленты.
    /// - Output: представление кнопки или пусто при включённом follow.
    /// - What: показывает кнопку, пока latch follow выключен; нажатие
    ///   активирует follow и скроллит к низу (или к хвосту при среднем окне).
    /// - Dependencies: `activateTailFollow`, `jumpToLatest`, `ChatScrollLogic`.
    @ViewBuilder
    func scrollToBottomOverlay(proxy: ScrollViewProxy, messageCount: Int) -> some View {
        if ChatScrollLogic.showsScrollToBottomButton(
            isBottomVisible: isChatBottomVisible,
            messageCount: messageCount
        ) {
            ScrollToBottomButton {
                // Активное сообщение и latch — сразу, до скролла: иначе
                // транзит и поздняя компенсация пагинации возвращают
                // вьюпорт в середину истории (owner 2026-12-11).
                activateTailFollow()
                if messageStore.hasNewerMessages {
                    jumpToLatest(proxy: proxy)
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(ChatScrollLogic.bottomAnchorID, anchor: .bottom)
                    }
                }
            }
            .padding(.trailing, 16)
            .padding(.bottom, 12)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .animation(.easeOut(duration: 0.15), value: isChatBottomVisible)
        }
    }

    /// Явный переход к самому низу (кнопка «вниз» / jumpToLatest): latch и
    /// активное сообщение обновляются СРАЗУ, до анимации. Иначе транзитные
    /// снапшоты разрешают «текущим» промежуточные сообщения, а асинхронная
    /// компенсация пагинации возвращает вьюпорт к якорю в середине истории —
    /// пользователь видел откат к 5-му сообщению из 9 (owner report,
    /// 2026-12-11).
    func activateTailFollow() {
        isChatBottomVisible = true
        messageStore.isPinnedToBottom = true
        lastScrollOffsetY = ChatScrollBridge.shared.currentSnapshot().offsetY
        let lastUserID = messageStore.navigatorIndex.last?.id
            ?? displayMessages.last(where: { $0.role == .user })?.id
        if let lastUserID { currentUserMessageID = lastUserID }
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
                // Директива владельца (2026-12-11): асинхронная компенсация
                // пагинации НЕ тянет вьюпорт НИКОГДА — она только пересчитывает
                // кадры строк, чтобы «текущее сообщение» оставалось верным.
                // Тянет ленту исключительно кнопка «вниз» (activateTailFollow).
                chatRowFrames = ChatNavigatorLayoutLogic.shifted(chatRowFrames, by: shift)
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
        // контента двигает скролл только при включённом follow — кнопка
        // «вниз» скрыта (правило владельца, см. заголовок файла).
        if let latestID = displayMessages.last?.id, let frame = value[latestID],
           latestContentBottom != frame.maxY {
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
        // Вход в чат — все спойлеры закрыты (owner report 2026-12-06):
        // выбор предыдущего чата не протекает в новый.
        ChatSpoilerStore.shared.reset()
        // Frames belong to the previous chat's content. Keeping them would
        // resolve a highlight against the wrong rows for one layout pass.
        chatRowFrames = [:]
        // Замеры низа/диапазона тоже относятся к прошлому чату: со старым
        // latestContentBottom первый снапшот новой сессии считал pin по чужой
        // геометрии и мог прокрутить ленту в случайное место.
        latestContentBottom = 0
        // Scroll-latch прошлого чата (F-MV-1): новый чат открывается у низа,
        // а прошлый offset принадлежал чужой геометрии.
        lastScrollOffsetY = 0
        isChatBottomVisible = true
        currentUserMessageID = nil
        DispatchQueue.main.async {
            proxy.scrollTo(ChatScrollLogic.bottomAnchorID, anchor: .bottom)
        }
        loadDraft(for: newID)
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
            parkQueuedEditIfLeaving(for: nil)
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
            let target = queued.sessionID.flatMap { id in
                appState.sessions.first { $0.id == id }
            } ?? appState.selectedSession
            guard SubagentChatAccessLogic.canCompose(target) else {
                appState.shellActionNotice = L.t(AppLocalizationKey.locSubagentChatReadOnly)
                messageQueue.enqueue(
                    text: queued.text,
                    files: queued.files,
                    images: queued.images,
                    type: queued.type,
                    sessionID: queued.sessionID,
                    expectedTaskID: queued.expectedTaskID
                )
                return
            }
            // F-ET-5: inline-директива фактически отправляется — задача
            // завершена (queuedInline → done), а не висит вечно.
            if let taskID = queued.expectedTaskID, let taskSessionID = queued.sessionID {
                ExpectedTaskStore.shared.update(id: taskID, sessionID: taskSessionID) { stored in
                    _ = ExpectedTaskStatusLogic.transition(&stored, to: .done)
                }
            }
            // Tracked in `currentTask` so Stop cancels a queued turn too
            // (audit 2026-12-11, F11).
            self.currentTask = Task {
                await self.sendDirectly(
                    text: queued.text,
                    files: queued.files,
                    images: queued.images,
                    agentModeOverride: queued.type.toAgentMode,
                    sessionID: queued.sessionID
                )
            }
        }
        // Notes about dispatched parallel tasks are ordinary persisted
        // messages: the user sees them immediately and the model gets them on
        // its next call (the in-flight turn's context is never mutated).
        let store = messageStore
        ExpectedTaskDispatcher.shared.noteSink = { sessionID, text in
            let message = Message(role: .assistant, content: text,
                                  agentName: "orchestrator", isFinished: true)
            DatabaseBridge.shared.saveMessage(message, sessionId: sessionID)
            if store.currentSessionID == sessionID {
                store.append(message, to: sessionID)
            }
        }
        // Orchestrator intake limits come from Settings; applied when idle.
        ExpectedTaskDispatcher.shared.applyLimits(ExpectedTaskLimits.resolved(
            maxParallel: appState.settings.expectedTaskMaxParallel,
            maxPerChat: appState.settings.expectedTaskMaxPerChat,
            verifyRequired: appState.settings.expectedTaskVerifyRequired
        ))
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
