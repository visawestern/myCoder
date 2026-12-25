import SwiftUI

/// Лента чата и колонка с полем ввода, вынесенные из `ChatPanelView.body`.
/// Каждый кусок — отдельная функция с явным типом результата: так
/// компилятор проверяет их по отдельности, а не одной огромной цепочкой
/// (type-check timeout в сборке x86, owner 2026-12-12).
extension ChatPanelView {
    /// - Input: снимок фида.
    /// - Output: колонка: лента, карточки, панель ввода.
    /// - What: обычный режим чата (не центрированный ввод и не браузер).
    /// - Dependencies: `chatScrollArea`, `BottomInputBar`, сторы панели.
    package func chatColumn(feed: ChatFeedSnapshot, canonicalFeed: ChatFeedSnapshot,
                            passiveCapture: PassiveChatDisplayCapture, structuralStamp: StructuralStamp?) -> some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                chatScrollArea(feed: feed, canonicalFeed: canonicalFeed, proxy: proxy,
                               passiveCapture: passiveCapture, structuralStamp: structuralStamp)
            }

            ComposerAttachmentPreview(store: attachmentStore)

            if let pending = appState.pendingQuestionRequest,
               pending.sessionID == messageStore.currentSessionID,
               orchestratorQuestionCardVisible(pending) {
                PlanQuestionCardView(questions: pending.questions) { answers in
                    submitQuestionAnswers(answers)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            // A model switch into a smaller context window compacts
            // the chat before it continues. The banner is the visible
            // control of that compaction: stop, rollback, retry, or
            // pick a model with a larger window.
            if let notice = appState.modelSwitchCompactionNotice {
                ModelSwitchCompactionBanner(
                    notice: notice,
                    onStop: { stopModelSwitchCompaction() },
                    onRollback: { rollbackModelSwitchCompaction() },
                    onRetry: { retryModelSwitchCompaction() },
                    onChooseModel: { chooseLargerModel($0) },
                    onDismiss: { dismissModelSwitchCompactionNotice() }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }

            if let parent = appState.subagentParentSession {
                SubagentParentBreadcrumb(parent: parent) {
                    appState.selectSession(parent)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
            }

            ChatHistorySaveWarning(isVisible: messageStore.hasUnsavedHistoryChanges)

            BottomInputBar(
                messageText: $messageText,
                onSend: sendMessage,
                onStop: stopGeneration,
                isLoading: visibleSessionIsStreaming,
                attachmentStore: attachmentStore,
                expectedTaskStore: appState.environment.expectedTasks,
                onForceSendExpectedTask: { executeDeferredInline($0) },
                showFilePicker: $showFilePicker,
                messageQueue: messageQueue,
                contextUsage: currentContextUsage,
                isCompilingContext: appState.isCompilingContext,
                contextPreparationStage: appState.contextPreparationStage,
                isLoadingMessages: messageStore.isLoadingMessages,
                maxTextHeight: ComposerHeightLogic.maxHeight(panelHeight: panelHeight),
                lastAssistantReply: lastGoalPanelReply,
                onForceSendQueued: forceSendQueued,
                onEditQueued: editQueuedMessage
            )
        }
    }

    /// - Input: снимок фида и прокси прокрутки.
    /// - Output: лента с наблюдателями и оверлеями.
    /// - What: собирает ленту из трёх независимых кусков.
    /// - Dependencies: `chatScrollView`, `chatScrollObservers`, `chatScrollLifecycle`.
    package func chatScrollArea(feed: ChatFeedSnapshot, canonicalFeed: ChatFeedSnapshot, proxy: ScrollViewProxy,
                                passiveCapture: PassiveChatDisplayCapture, structuralStamp: StructuralStamp?) -> some View {
        let scroll = chatScrollView(feed: feed, passiveCapture: passiveCapture, structuralStamp: structuralStamp)
        let observed = chatScrollObservers(scroll, feed: feed, canonicalFeed: canonicalFeed,
                                           structuralStamp: structuralStamp, proxy: proxy)
        return chatScrollLifecycle(observed, feed: feed, structuralOwner: passiveStructuralRuntime.scope?.owner, proxy: proxy)
    }

    /// - Input: снимок фида.
    /// - Output: ScrollView ленты со штатными сигналами прокрутки и пробником моста.
    /// - What: строки сообщений, индикатор генерации, якорь низа.
    /// - Dependencies: `MessageRow`, `ChatScrollSystemSignals`, `ChatScrollProbe`.
    package func chatScrollView(feed: ChatFeedSnapshot, passiveCapture: PassiveChatDisplayCapture,
                                structuralStamp: StructuralStamp?) -> some View {
        let remountScope = PassiveChatRemountLedger.Scope(
            sceneID: passiveScrollSceneID, chatID: passiveCapture.chatID,
            projectRoot: passiveCapture.projectRoot)
        return ScrollView {
            chatFeedStack(feed: feed, passiveCapture: passiveCapture, structuralStamp: structuralStamp)
                .background(PassiveChatRemountMarker(ledger: passiveScrollRemountLedger, scope: remountScope,
                    revealController: structuralStamp == nil ? nil : passiveStructuralRuntime.anchor,
                    revealOwner: structuralStamp?.owner,
                    onViewportTransition: structuralStamp == nil ? nil : { sampleStructuralIdleViewport() })
                    .allowsHitTesting(false).accessibilityHidden(true))
                .passiveEagerAnchorContentExtent(stamp: structuralStamp)
        }
        .chatScrollSpaceReporter()
        // Штатные сигналы прокрутки SwiftUI (macOS 26): старт у
        // низа, высота вьюпорта, фаза жеста. Вынесены в
        // модификатор, чтобы не утяжелять проверку типов body.
        .modifier(ChatScrollSystemSignals(
            viewportHeight: $chatViewportHeight,
            allowsInitialTailPlacement: isChatBottomVisible && !scrollTracking.releasedByLiveOffset,
            priorNativeTailEligible: passiveScrollRemountLedger.allowsInitialTail(for: remountScope),
            onUserScroll: { notePassiveStructuralInteraction() },
            onUserScrollSettled: structuralStamp == nil ? nil : { sampleStructuralIdleViewport() }))
        .background(
            // Live scroll diagnostics: the probe climbs to the
            // enclosing NSScrollView and registers it with the
            // bridge for /api/scroll. It lives OUTSIDE the
            // LazyVStack so it exists even when the lazy stack
            // has no visible rows.
            ChatScrollProbe()
                .frame(width: 0, height: 0)
        )
        // Консоль генерации живёт секцией правого сайдбара (owner
        // 2026-12-15): модальное окно закрывало проекты из вида.
    }

    /// - Input: снимок фида.
    /// - Output: стек со строками ленты — eager или ленивый по размеру сессии.
    /// - What: короткая сессия строится обычным `VStack` (все строки размечены
    ///   по-настоящему, прыжок вниз не может попасть в оценённую пустоту
    ///   `LazyVStack`); длинная — ленивым, как раньше. Выбор стабилен внутри
    ///   сессии и не зависит от подгрузки страниц (S1b, owner 2026-12-13);
    ///   решение замораживается в `MessageStore` (A2).
    /// - Dependencies: `MessageRow`, `ChatScrollProbe`,
    ///   `MessageStore.visibleUsesEagerFeedStack`.
    package func chatFeedStack(feed: ChatFeedSnapshot, passiveCapture: PassiveChatDisplayCapture,
                               structuralStamp: StructuralStamp?) -> some View {
        ChatFeedStackLayout.make(
            usesEagerStack: messageStore.visibleUsesEagerFeedStack,
            viewportHeight: chatViewportHeight,
            loadingIndicator: { feedLoadingIndicator },
            rows: { feedContent(feed: feed, passiveCapture: passiveCapture, structuralStamp: structuralStamp) }
        )
        .modifier(PassiveChatDisplayScope(
            chatID: passiveCapture.chatID, projectRoot: passiveCapture.projectRoot,
            boundOwner: structuralStamp.map { .init(owner: $0.owner, projectRoot: $0.projectRoot) }))
    }

    /// Индикатор загрузки ленты (строка сверху, пока читается база).
    /// - Input: нет (состояние читается из стора).
    /// - Output: индикатор или пусто.
    /// - What: общий вид для обоих стеков ленты.
    /// - Dependencies: `ChatLoadingIndicatorLogic`.
    @ViewBuilder
    package var feedLoadingIndicator: some View {
        if ChatLoadingIndicatorLogic.presentation(
            isLoading: messageStore.isLoadingMessages,
            messageCount: messageStore.messages.count
        ) == .inline {
            HStack(spacing: 8) {
                Spacer()
                ProgressView().scaleEffect(0.8)
                Text(L.t(AppLocalizationKey.locLoadingMessages))
                    .interfaceFont(size: 12)
                    .foregroundColor(Color.mimo.textMuted)
                Spacer()
            }.padding(.vertical, 8)
        }
    }

    /// Содержимое ленты: строки, индикатор генерации, якорь низа, пробник.
    /// - Input: снимок фида.
    /// - Output: строки с репортерами кадров в content-пространстве.
    /// - What: общий билдер для eager- и ленивого стеков.
    /// - Dependencies: `MessageRow`, `ChatScrollProbe`.
    @ViewBuilder
    package func feedContent(feed: ChatFeedSnapshot, passiveCapture: PassiveChatDisplayCapture,
                             structuralStamp: StructuralStamp?) -> some View {
        let hydration = visiblePartsHydration
        ForEach(feed.indexedMessages, id: \.element.id) { index, message in
            if let separator = feed.separators[index] {
                WorkedTimeSeparator(label: separator)
            }

            MessageRow(
                message: message,
                projectRoot: appState.toolWorkingDirectory,
                sessionID: messageStore.currentSessionID,
                pairIndex: feed.pairKeys[message.id],
                isHighlighted: message.id == highlightedMessageID,
                theme: appState.appTheme,
                partsHydration: hydration
            )
                .equatable()
                .modifier(PassiveTextPoolRowScope(
                    chatID: passiveCapture.confirmedChatID(
                        chatID: messageStore.currentSessionID, projectRoot: appState.toolWorkingDirectory),
                    messageID: message.id))
                .id(message.id)
                .chatRowFrameReporter(
                    id: message.id,
                    isUser: message.role == .user,
                    isLatest: message.id == feed.lastMessageID,
                    passiveAnchorStamp: structuralStamp
                )
        }

        // Живой индикатор генерации в самом чате:
        // строка состояния далеко внизу, а чат при
        // ожидании модели не должен выглядеть
        // зависшим (owner request 2026-12-03).
        if visibleSessionIsStreaming {
            HStack(spacing: 8) {
                // Звёздочка по запросу владельца открывает консоль
                // генерации этого чата (лог каждого действия со временем).
                Button {
                    // Без анимации: раскладка не должна «плыть» при открытии
                    // консоли (живой отчёт 17.12).
                    appState.layout.activateConsole(.generationIndicator)
                } label: {
                    Image(systemName: "sparkle")
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.brand)
                }
                .buttonStyle(.plain)
                .help(L.t("Generation log"))
                .accessibilityIdentifier("generationLogButton")
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.7)
                // Подпись из единого состояния хода (книга, п. 4.3).
                GenerationPhaseText(sessionID: messageStore.currentSessionID)
                // Ошибка запроса / повтор / ожидание одобрения — временно рядом.
                GenerationStatusText(sessionID: messageStore.currentSessionID, retrySignal: retryNowSignal,
                                     store: appState.environment.console.store)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .transition(.opacity)
            .accessibilityIdentifier("chatGenerationIndicator")
        }

        Color.clear
            .frame(height: 1)
            .id(ChatScrollLogic.bottomAnchorID)

        // Attachment point for the scroll bridge inside the content near
        // the bottom sentinel. The outer .background probe in
        // `chatScrollView` remains the always-present fallback.
        ChatScrollProbe()
            .frame(width: 0, height: 0)
    }

    /// - Input: лента, снимок фида, прокси.
    /// - Output: лента с наблюдателями изменений.
    /// - What: следование за низом, смена сессии, фокус сообщения, черновик.
    /// - Dependencies: `followTailOnContentGrowth`, `handleSessionChange`, `applyPendingMessageFocus`.
    package func chatScrollObservers<Content: View>(
        _ content: Content, feed: ChatFeedSnapshot, canonicalFeed: ChatFeedSnapshot,
        structuralStamp: StructuralStamp?, proxy: ScrollViewProxy
    ) -> some View {
        let structuralIDs = structuralStamp.map { _ in feed.messages.map(\.id) }
        return content
            .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                if let structuralIDs {
                    scheduleStructuralFrames(packets, stamp: structuralStamp, ids: structuralIDs, proxy: proxy)
                }
            }
            .onPreferenceChange(ChatRowFrameKey.self) { value in
                if let structuralStamp, let structuralIDs {
                    guard passiveStructuralRuntime.desired?.stamp == structuralStamp else { return }
                    let ids = Set(structuralIDs)
                    chatRowFrames = chatRowFrames.filter { ids.contains($0.key) }
                    handleUserRowFrames(value.filter { ids.contains($0.key) }, latestID: feed.lastMessageID)
                } else {
                    handleUserRowFrames(value, latestID: feed.lastMessageID)
                }
            }
            .onChange(of: ChatScrollLogic.revision(messages: canonicalFeed.messages)) { _, _ in
                positionFirstHistoryAtTail(proxy: proxy)
                followTailOnContentGrowth()
                updateCurrentVisibleUserMessage()
            }
            .onChange(of: messageStore.currentSessionID) { _, newID in
                handleSessionChange(newID, proxy: proxy)
            }
            .onChange(of: appState.messageFocusRequest?.token) { _, _ in
                applyPendingMessageFocus(proxy: proxy)
            }
            .onChange(of: messageStore.loadedSessionID) { _, _ in
                positionFirstHistoryAtTail(proxy: proxy)
                applyPendingMessageFocus(proxy: proxy)
            }
            .onChange(of: messageText) { _, _ in
                saveDraftImmediately()
            }
    }

    /// - Input: лента, снимок фида, прокси.
    /// - Output: лента с жизненным циклом и оверлеями.
    /// - What: ставит/снимает мосты прокрутки; кнопка «вниз» и навигатор.
    /// - Dependencies: `ChatScrollBridge`, `UserMessageNavigator`.
    package func chatScrollLifecycle<Content: View>(
        _ content: Content, feed: ChatFeedSnapshot, structuralOwner: ChatTurnDisplayPolicy.Owner?, proxy: ScrollViewProxy
    ) -> some View {
        content
            .onAppear {
                // Вложения пишутся в черновик тем же путём, что и
                // текст: каждое изменение стора — сразу в БД.
                attachmentStore.onChange = { saveDraftImmediately() }
                installComposerInputObserver()
                installScrollWheelMonitor()
                scrollToBottomOnAppear(proxy: proxy)
                applyPendingMessageFocus(proxy: proxy)
                ChatScrollBridge.shared.registerAnchorJumper { id, anchor in
                    // Переход по якорю — уход от низа (C9).
                    releaseTailFollow()
                    notePassiveStructuralInteraction()
                    if requestStructuralNavigation(targetID: id, intent: .bridge(anchor), proxy: proxy) { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(id, anchor: anchor)
                    }
                }
                // Рост документа / сжатие вьюпорта: пока follow
                // включён, низ остаётся на месте (C2).
                ChatScrollBridge.shared.onGeometryChange = {
                    followTailOnContentGrowth()
                }
                // W1: вставка старой страницы сверху не двигает
                // видимые строки.
                installWindowHooks()
                // Один AppKit-наблюдатель вместо трёх
                // GeometryReader-preferences на каждый кадр.
                ChatScrollBridge.shared.onScroll = { snapshot in
                    applyScrollSnapshot(snapshot, proxy: proxy)
                }
                applyScrollSnapshot(ChatScrollBridge.shared.currentSnapshot(), proxy: proxy)
            }
            .onDisappear {
                passiveStructuralRuntime.disappear(expectedOwner: structuralOwner)
                attachmentStore.onChange = nil
                removeComposerInputObserver()
                removeScrollWheelMonitor()
                scrollTracking.pendingOpeningTail = nil
                scrollTracking.pendingTailJump = nil
                ChatScrollBridge.shared.onScroll = nil
                ChatScrollBridge.shared.onGeometryChange = nil
                removeWindowHooks()
                ChatScrollBridge.shared.clearAnchorJumper()
                ChatScrollBridge.shared.detach()
            }
            .overlay(alignment: .bottomTrailing) {
                scrollToBottomOverlay(proxy: proxy, messageCount: feed.count)
            }
            .overlay(alignment: .trailing) {
                UserMessageNavigator(
                    entries: messageStore.presentedNavigatorIndex,
                    currentMessageID: currentUserMessageID
                ) { messageID in
                    jumpToNavigatorMessage(messageID, proxy: proxy)
                }
                .padding(.trailing, 12)
            }
    }
}
