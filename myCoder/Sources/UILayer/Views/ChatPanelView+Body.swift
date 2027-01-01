import SwiftUI
import MyCoderServices

/// Лента чата и колонка с полем ввода, вынесенные из `ChatPanelView.body`.
/// Каждый кусок — отдельная функция с явным типом результата: так
/// компилятор проверяет их по отдельности, а не одной огромной цепочкой
/// (type-check timeout в сборке x86, owner 2026-12-12).
extension ChatPanelView {
    #if DEBUG
    private static let reportsOpening = ProcessInfo.processInfo.environment["MYCODER_QA_OPENING_METRICS"] == "1"
    #endif
    /// - Input: снимок фида.
    /// - Output: колонка: лента, карточки, панель ввода.
    /// - What: обычный режим чата (не центрированный ввод и не браузер).
    /// - Dependencies: `chatScrollArea`, `BottomInputBar`, сторы панели.
    package func chatColumn(feed: ChatFeedSnapshot, canonicalFeed: ChatFeedSnapshot,
                            passiveCapture: PassiveChatDisplayCapture, structuralStamp: StructuralStamp?,
                            ordinaryPrepend: PassiveOrdinaryPrependRuntime.Publication? = nil) -> some View {
        passiveVisualHistoryHost(VStack(spacing: 0) {
            passiveVisualHistoryEntry(ScrollViewReader { proxy in
                chatScrollArea(feed: feed, canonicalFeed: canonicalFeed, proxy: proxy,
                               passiveCapture: passiveCapture, structuralStamp: structuralStamp, ordinaryPrepend: ordinaryPrepend)
            })

            ComposerAttachmentPreview(store: attachmentStore)

            if let pending = appState.pendingQuestionRequest,
               pending.sessionID == messageStore.currentSessionID,
               orchestratorQuestionCardVisible(pending) {
                PlanQuestionCardView(questions: pending.questions) { answers in
                    submitQuestionAnswers(answers, expectedRequestID: pending.requestID)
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

            pointGuideControls
            manualGuideChooserEntry

            BottomInputBar(
                messageText: draftTextEditingBinding,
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
            .task(id: appState.effectiveContextMode != .normal && appState.selectedWorkspace != nil) {
                await warmPointLibrary()
            }
        })
    }
    /// - Input: снимок фида и прокси прокрутки.
    /// - Output: лента с наблюдателями и оверлеями.
    /// - What: собирает ленту из трёх независимых кусков.
    /// - Dependencies: `chatScrollView`, `chatScrollObservers`, `chatScrollLifecycle`.
    package func chatScrollArea(feed: ChatFeedSnapshot, canonicalFeed: ChatFeedSnapshot, proxy: ScrollViewProxy,
                                passiveCapture: PassiveChatDisplayCapture, structuralStamp: StructuralStamp?,
                                ordinaryPrepend: PassiveOrdinaryPrependRuntime.Publication?) -> some View {
        // A canceled provisional lazy body may still have a captured suffix.
        // If its current local window is gone, publish the full canonical feed.
        let candidateFeed = !messageStore.visibleUsesEagerFeedStack && passiveLazyStructural.window == nil ? canonicalFeed : feed
        let lazyPrepend = lazyPrependPresentation(canonical: canonicalFeed, presented: candidateFeed, structuralStamp: structuralStamp)
        let rendered = !messageStore.visibleUsesEagerFeedStack && lazyPrepend == nil ? canonicalFeed : candidateFeed
        return ChatScrollPresentationMount { mountID in
            let scroll = chatScrollView(feed: rendered, passiveCapture: passiveCapture, structuralStamp: structuralStamp,
                                        ordinaryPrepend: ordinaryPrepend, lazyPrepend: lazyPrepend,
                                        presentation: ordinaryScrollPresentation(proxy: proxy, mountID: mountID))
            let observed = chatScrollObservers(scroll, feed: rendered, canonicalFeed: canonicalFeed,
                                               structuralStamp: structuralStamp, ordinaryPrepend: ordinaryPrepend,
                                               proxy: proxy, mountID: mountID)
            return chatScrollLifecycle(observed, feed: rendered, structuralOwner: passiveStructuralRuntime.scope?.owner,
                                       ordinaryScope: ordinaryPrepend?.scope, lazyPrepend: lazyPrepend, proxy: proxy, mountID: mountID)
        }
    }

    /// - Input: снимок фида.
    /// - Output: ScrollView ленты со штатными сигналами прокрутки и пробником моста.
    /// - What: строки сообщений, индикатор генерации, якорь низа.
    /// - Dependencies: `MessageRow`, `ChatScrollSystemSignals`, `ChatScrollProbe`.
    package func chatScrollView(feed: ChatFeedSnapshot, passiveCapture: PassiveChatDisplayCapture,
                                structuralStamp: StructuralStamp?, ordinaryPrepend: PassiveOrdinaryPrependRuntime.Publication?,
                                lazyPrepend: PassiveLazyPrependRuntime.Publication? = nil,
                                presentation: ChatScrollPresentationCallbacks? = nil) -> some View {
        let geometryStamp = structuralStamp ?? ordinaryPrepend?.stamp
        let localController: PassiveEagerRevealAnchorController? = structuralStamp != nil ? passiveStructuralRuntime.anchor
            : ordinaryPrepend.map { _ in passiveOrdinaryPrepend.geometry.controller }
        let timingTicket = visibleProseOpeningTicket(capture: passiveCapture)
        #if DEBUG
        didPresentFeed?(feed.messages.map(\.id))
        if Self.reportsOpening, let timer = passiveStructuralUIServices?.visibleProseOpeningTiming {
            let count = timer.snapshot().attempts
            let line = "[feed] n=\(count) raw=\(messageStore.messages.count) display=\(feed.count) navigator=\(messageStore.passiveLocalNavigatorReady)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        #endif
        let remountScope = PassiveChatRemountLedger.Scope(
            sceneID: passiveScrollSceneID, chatID: passiveCapture.chatID,
            projectRoot: passiveCapture.projectRoot)
        return PassiveChatScrollRoot.make(
            presentation: presentation, ledger: passiveScrollRemountLedger, scope: remountScope,
            geometryStamp: geometryStamp, revealController: localController,
            viewportHeight: $chatViewportHeight,
            allowsInitialTailPlacement: isChatBottomVisible && !scrollTracking.releasedByLiveOffset,
            viewportTransition: { inlineViewportTransition(structuralStamp: structuralStamp, lazyPrepend: lazyPrepend) },
            onUserScroll: {
                if let timingTicket {
                    passiveStructuralUIServices?.visibleProseOpeningTiming.cancel(intentID: timingTicket.intentID)
                }
                if let ordinaryPrepend { passiveOrdinaryPrepend.noteInteraction(expectedScope: ordinaryPrepend.scope) }
                if let lazyPrepend {
                    if inlineHistory.request?.capture.nativeStamp == lazyPrepend.stamp { inlineHistory.interrupt() }
                    passiveLazyPrepend.noteInteraction(expectedScope: lazyPrepend.scope)
                    if let owner = passiveLazyStructural.candidate?.scope ?? passiveLazyStructural.desired?.scope,
                       owner != lazyPrepend.scope { return }
                }
                notePassiveStructuralInteraction(notifyOrdinary: false)
            },
            onUserScrollSettled: {
                notePassiveIdleScrollSettled(structuralStamp: structuralStamp)
                if inlineHistory.request?.capture.nativeStamp == lazyPrepend?.stamp, lazyPrepend != nil {
                    noteInlineEarlierCache(publication: lazyPrepend)
                }
            }
        ) {
            chatFeedStack(feed: feed, passiveCapture: passiveCapture, structuralStamp: structuralStamp,
                          ordinaryStamp: ordinaryPrepend?.stamp, lazyStamp: lazyPrepend?.stamp,
                          proseOpeningTicket: timingTicket,
                          usesLegacyScrollProbe: presentation == nil)
        }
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
                               structuralStamp: StructuralStamp?, ordinaryStamp: StructuralStamp? = nil,
                               lazyStamp: PassiveLazyPrependStamp? = nil,
                               proseOpeningTicket: PassiveVisibleProseOpeningTiming.Ticket? = nil,
                               usesLegacyScrollProbe: Bool = true) -> some View {
        PassiveChatFeedSurface.makeStack(
            usesEagerStack: messageStore.visibleUsesEagerFeedStack,
            viewportHeight: chatViewportHeight,
            capture: passiveCapture,
            boundOwner: structuralStamp.map { .init(owner: $0.owner, projectRoot: $0.projectRoot) },
            lazyOwnerStamp: lazyStamp,
            loadingIndicator: { feedLoadingIndicator },
            rows: { feedContent(feed: feed, passiveCapture: passiveCapture,
                                structuralStamp: structuralStamp ?? ordinaryStamp, lazyStamp: lazyStamp,
                                proseOpeningTicket: proseOpeningTicket, usesLegacyScrollProbe: usesLegacyScrollProbe) }
        )
        .environment(\.browserFileMenuCapture, browserFileMenuCapture(for: passiveCapture))
        .onDisappear {
            if let proseOpeningTicket {
                passiveStructuralUIServices?.visibleProseOpeningTiming.cancel(intentID: proseOpeningTicket.intentID)
            }
        }
    }

    /// - Input: ordinary immutable feed's matching live capture.
    /// - Output: scene-owned measurement ticket or nil, without layout changes.
    /// - What: bind only the current selected actual feed before its native draw.
    /// - Dependencies: existing scene, display scope and UI-only timer.
    private func visibleProseOpeningTicket(
        capture: PassiveChatDisplayCapture
    ) -> PassiveVisibleProseOpeningTiming.Ticket? {
        guard let scene = passiveScrollSceneID,
              let services = passiveStructuralUIServices, services === appState.uiServices,
              services.visibleProseOpeningTiming.hasPendingIntent,
              let chatID = capture.confirmedChatID(chatID: messageStore.currentSessionID,
                                                  projectRoot: appState.toolWorkingDirectory),
              appState.selectedSession?.id.utf8.elementsEqual(chatID.utf8) == true,
              let scope = passiveStructuralRuntime.scope, scope.owner.windowID == scene,
              scope.owner.chatID.utf8.elementsEqual(chatID.utf8),
              scope.projectRoot.utf8.elementsEqual(capture.projectRoot.utf8),
              scope.hydrationVisitID == messageStore.partsHydrationVisitID else { return nil }
        return services.visibleProseOpeningTiming.bind(owner: scope.owner, projectRoot: scope.projectRoot,
                                                       panel: workspacePanelVisibility)
    }

    /// Содержимое ленты: строки, индикатор генерации, якорь низа, пробник.
    /// - Input: снимок фида.
    /// - Output: строки с репортерами кадров в content-пространстве.
    /// - What: общий билдер для eager- и ленивого стеков.
    /// - Dependencies: `MessageRow`, `ChatScrollProbe`.
    @ViewBuilder
    package func feedContent(feed: ChatFeedSnapshot, passiveCapture: PassiveChatDisplayCapture,
                             structuralStamp: StructuralStamp?, lazyStamp: PassiveLazyPrependStamp? = nil,
                             proseOpeningTicket: PassiveVisibleProseOpeningTiming.Ticket? = nil,
                             usesLegacyScrollProbe: Bool = true) -> some View {
        let hydration = visiblePartsHydration
        let inline = ordinaryInlineRows(stamp: lazyStamp)
        PassiveChatFeedSurface.makeRows(
            feed: inline?.feed ?? feed, frameStamp: structuralStamp, proseOpeningTicket: proseOpeningTicket,
            lazyPrepend: lazyStamp.map { (registry: passiveLazyPrepend.registry, stamp: $0) },
            inline: inline,
            focusTarget: pendingFocusGeometryTarget,
            confirmedChatID: {
                passiveCapture.confirmedChatID(
                    chatID: messageStore.currentSessionID, projectRoot: appState.toolWorkingDirectory)
            },
            separator: { WorkedTimeSeparator(label: $0) },
            row: { message, pairIndex in
                MessageRow(
                    message: message,
                    projectRoot: appState.toolWorkingDirectory,
                    sessionID: messageStore.currentSessionID,
                    pairIndex: pairIndex,
                    isHighlighted: message.id == highlightedMessageID,
                    theme: appState.appTheme,
                    partsHydration: inline?.markers[message.id] == nil ? hydration : inline?.hydration
                )
            })

        // Живой индикатор генерации в самом чате:
        // строка состояния далеко внизу, а чат при
        // ожидании модели не должен выглядеть
        // зависшим (owner request 2026-12-03).
        if visibleSessionIsStreaming { chatFeedGenerationIndicator() }

        Color.clear
            .frame(height: 1)
            .id(ChatScrollLogic.bottomAnchorID)

        // Retain the original sentinel probe only for direct diagnostic
        // fixtures; the ordinary owned probe is outside lazy rows above.
        if usesLegacyScrollProbe {
            ChatScrollProbe().frame(width: 0, height: 0)
        }
    }

    /// - Input: current visible generation state (the caller owns the condition).
    /// - Output: the live indicator in a bounded chat column.
    /// - What: keep the status and retry button inside the chat width.
    /// - Dependencies: scene panel visibility and existing phase/status controls.
    private func chatFeedGenerationIndicator() -> some View {
        GenerationRowLayout {
            HStack(spacing: 8) {
                // Звёздочка по запросу владельца открывает консоль
                // генерации этого чата (лог каждого действия со временем).
                Button {
                    // Без анимации: раскладка не должна «плыть» при открытии
                    // консоли (живой отчёт 17.12).
                    WorkspacePanelVisibilityPresentation.resolved(
                        workspacePanelVisibility, fallback: appState.layout).activateConsole(.generationIndicator)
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
                GenerationStatusText(sessionID: messageStore.currentSessionID,
                                     visitID: messageStore.partsHydrationVisitID,
                                     retryCenter: appState.environment.turnPhases,
                                     store: appState.environment.console.store) {
                    let visible = messageStore.currentSessionID
                    let selected = appState.selectedSession?.id
                    let matches = visible.map { selected?.utf8.elementsEqual($0.utf8) == true } ?? false
                    return (matches ? visible : nil, messageStore.partsHydrationVisitID)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .accessibilityIdentifier("chatGenerationIndicator")
    }

    /// - Input: лента, снимок фида, прокси.
    /// - Output: лента с наблюдателями изменений.
    /// - What: следование за низом, смена сессии, фокус сообщения, черновик.
    /// - Dependencies: `followTailOnContentGrowth`, `handleSessionChange`, `applyPendingMessageFocus`.
    package func chatScrollObservers<Content: View>(
        _ content: Content, feed: ChatFeedSnapshot, canonicalFeed: ChatFeedSnapshot,
        structuralStamp: StructuralStamp?, ordinaryPrepend: PassiveOrdinaryPrependRuntime.Publication?,
        proxy: ScrollViewProxy, mountID: UUID
    ) -> some View {
        let structuralIDs = structuralStamp.map { _ in feed.messages.map(\.id) }
        return content
            .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                if let structuralIDs {
                    scheduleStructuralFrames(packets, stamp: structuralStamp, ids: structuralIDs, proxy: proxy)
                } else if let ordinaryPrepend {
                    passiveOrdinaryPrepend.scheduleFrames(packets, publication: ordinaryPrepend)
                }
            }
            .onPreferenceChange(ChatRowFrameKey.self) { value in
                if let structuralStamp, let structuralIDs {
                    guard passiveStructuralRuntime.desired?.stamp == structuralStamp else { return }
                    let ids = Set(structuralIDs)
                    chatRowFrames = chatRowFrames.filter { ids.contains($0.key) }
                    handleUserRowFrames(value.filter { ids.contains($0.key) }, latestID: feed.lastMessageID)
                } else if let ordinaryPrepend {
                    guard passiveOrdinaryPrepend.geometry.desired == ordinaryPrepend else { return }
                    handleUserRowFrames(value, latestID: feed.lastMessageID,
                        deferOwnedPrependCorrection: passiveOrdinaryPrepend.deferOwnedLegacyRowCorrection(for: ordinaryPrepend))
                } else {
                    handleUserRowFrames(value, latestID: feed.lastMessageID)
                }
            }
            .onPreferenceChange(ChatFocusGeometryFrameKey.self) { frames in
                reportFocusGeometry(frames, mountID: mountID)
            }
            .onChange(of: ChatScrollLogic.revision(messages: canonicalFeed.messages)) { _, _ in
                positionFirstHistoryAtTail(proxy: proxy)
                followTailOnContentGrowth()
                updateCurrentVisibleUserMessage()
            }
            .onChange(of: messageStore.currentSessionID) { _, newID in
                handleSessionChange(newID, proxy: proxy)
            }
            .onChange(of: appState.messageFocusRequest?.token) { _, token in
                if token == nil { positionFirstHistoryAtTail(proxy: proxy) }
                else { applyPendingMessageFocus(proxy: proxy) }
            }
            .onChange(of: messageStore.loadedSessionID) { _, _ in
                positionFirstHistoryAtTail(proxy: proxy)
                applyPendingMessageFocus(proxy: proxy)
            }
            .onChange(of: messageStore.isLoadingOlder) { _, loading in
                if !loading { applyPendingMessageFocus(proxy: proxy) }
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
        _ content: Content, feed: ChatFeedSnapshot, structuralOwner: ChatTurnDisplayPolicy.Owner?,
        ordinaryScope: PassiveOrdinaryPrependRuntime.Geometry.Scope?,
        lazyPrepend: PassiveLazyPrependRuntime.Publication? = nil, proxy: ScrollViewProxy,
        mountID: UUID
    ) -> some View {
        inlineHistoryLifecycle(content, publication: lazyPrepend, proxy: proxy)
            .onChange(of: lazyPrepend?.stamp) { _, _ in
                guard let lazyPrepend else { return }
                passiveLazyPrepend.issueProxy(for: lazyPrepend, proxy: { id, anchor in
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
                })
                observeLazyStructuralPublication(lazyPrepend, proxy: proxy)
            }
            .onAppear { installOrdinaryScrollLifecycle(lazyPrepend: lazyPrepend, proxy: proxy, mountID: mountID) }
            .onChange(of: messageStore.passiveLocalNavigatorReady) { _, ready in
                // Same stamp: rearm only the native/source-gated observer at navigator readiness.
                guard ready, let lazyPrepend else { return }
                observeLazyStructuralPublication(lazyPrepend, proxy: proxy)
            }
            .onChange(of: ordinaryLatestTenOwnerKey) { _, _ in revokeOrdinaryLatestTenRead() }
            .onDisappear {
                revokeOrdinaryLatestTenRead(expectedStamp: lazyPrepend?.stamp)
                passiveStructuralRuntime.disappear(expectedOwner: structuralOwner)
                if let ordinaryScope { passiveOrdinaryPrepend.leave(expectedScope: ordinaryScope) }
                if let lazyPrepend {
                    if passiveLazyStructural.candidate?.scope == lazyPrepend.scope || passiveLazyStructural.desired?.scope == lazyPrepend.scope {
                        passiveLazyStructural.discard(native: passiveLazyPrepend)
                    }
                    passiveLazyPrepend.leave(expectedScope: lazyPrepend.scope)
                }
                attachmentStore.onChange = nil
                removeComposerInputObserver()
                removeScrollWheelMonitor()
                scrollTracking.pendingOpeningTail = nil
                scrollTracking.pendingTailJump = nil
                scrollTracking.leaveReadingMount(mountID)
                // End readiness only for this panel; native probe teardown owns the binding.
                chatScrollBridge.deactivatePresentation(owner: scrollTracking, mountID: mountID)
                removeWindowHooks()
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

    /// - Input: actual ordinary mounted scroll reader and current lazy publication.
    /// - Output: original local scroll, composer, wheel and navigation observers installed.
    /// - What: no new correction or tail-following policy; keep the mount's
    ///   existing callbacks together outside the modifier type-check chain.
    /// - Dependencies: existing ordinary scroll bridge and composer/window hooks.
    private func installOrdinaryScrollLifecycle(lazyPrepend: PassiveLazyPrependRuntime.Publication?,
                                                proxy: ScrollViewProxy, mountID: UUID) {
        scrollTracking.enterReadingMount(mountID)
        // Вложения пишутся в черновик тем же путём, что и
        // текст: каждое изменение стора — сразу в БД.
        attachmentStore.onChange = { saveDraftImmediately() }
        installComposerInputObserver()
        installScrollWheelMonitor()
        scrollToBottomOnAppear(proxy: proxy)
        // Pending focus waits for the first ready owned native snapshot.
        // W1: вставка старой страницы сверху не двигает видимые строки.
        installWindowHooks()
        // The exact native probe is now ready to deliver this panel's existing
        // callbacks and its own initial snapshot, never a peer's global sample.
        chatScrollBridge.activatePresentation(owner: scrollTracking, mountID: mountID)
        if let lazyPrepend { observeLazyStructuralPublication(lazyPrepend, proxy: proxy) }
    }
}
