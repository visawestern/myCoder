import SwiftUI
import AppKit

func localToolParts(
    _ parts: [MessagePartContent],
    settingResult result: String,
    callID: String
) -> [MessagePartContent] {
    parts.map { part in
        guard case .toolCall(let name, let args, _, let id) = part, id == callID else {
            return part
        }
        return .toolCall(name: name, args: args, result: result, callID: id)
    }
}

/// Composer contents saved while a queued message is being edited. Restored
/// after that edited message is sent so the user's in-progress draft is not lost.
struct ComposerDraftSnapshot {
    let text: String
    let files: [FileInfo]
    let images: [ClipboardImage]

    var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && files.isEmpty
            && images.isEmpty
    }
}

/// Точка привязки для подгрузки истории: строка, которая была на экране до
/// вставки страницы, её прежняя content-relative позиция и прежний offset.
/// После вставки компенсируем сдвиг строки тем же смещением скролла.
struct PaginationAnchor {
    let messageID: String
    let oldMinY: CGFloat
    let oldOffset: CGFloat
}

struct PreparedLocalToolCall {
    let call: WebToolCall
    let callID: String
    let validationError: WebToolValidationError?
    let approval: PendingToolApproval?
    /// Set in plan mode for mutating tools: the call is refused without a
    /// user prompt, and this reason is reported back to the model.
    let denialReason: String?

    var argsSummary: String {
        call.arguments.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }
}

struct ChatPanelView: View {
    @EnvironmentObject var appState: AppState
    @StateObject var messageStore = MessageStore()
    @StateObject var messageQueue = MessageQueue()
    @StateObject var attachmentStore = MessageAttachmentStore()
    @State var messageText = ""
    @State var stashedComposerDraft: ComposerDraftSnapshot?
    @State var restoreStashedDraftAfterSend = false
    @State var composerHoldsQueuedMessage = false
    @State var showFilePicker = false
    @State var streamingText = ""
    @State var currentAssistantMessageID: String?
    @State var currentTask: Task<Void, Never>?
    @State var previousSessionID: String?
    @State var isChatBottomVisible = true
    /// Последняя известная высота контента: рост при ленивой раскладке
    /// отличается от пользовательского скролла (offset не меняется, maxY растёт).
    /// Persistent content-space frames of loaded rows. LazyVStack reports only
    /// materialised rows, so frames are merged instead of replaced: off-screen
    /// rows keep their last known position and the navigator never loses the
    /// active number while the reader is between two messages.
    @State var chatRowFrames: [String: CGRect] = [:]
    /// True while a navigator jump loads a window and scrolls to it. Prefetch
    /// and auto-scroll are suppressed for that beat so the jump cannot fight
    /// the pagination anchor.
    @State var isNavigatorJumpInFlight = false
    /// Newer-page load guard after a jump into old history.
    @State var isLoadingNewerMessages = false
    /// Latest assistant row bottom in content coordinates. Unlike a document
    /// maximum this anchor remains valid when streamed text is replaced by a
    /// much shorter tool card.
    @State var latestContentBottom: CGFloat = 0
    /// Viewport measured once by the existing AppKit bridge; used only to size
    /// the streaming follow tail, not for per-frame SwiftUI preferences.
    @State var chatViewportHeight: CGFloat = 0
    /// Высота всей панели чата. Нужна только для потолка роста поля ввода:
    /// поле не должно включать внутреннюю прокрутку на пятой строке.
    @State var panelHeight: CGFloat = 0
    /// Отложенный запуск цели: чат был занят, поэтому стартовый промпт ждёт
    /// пустой очереди. Одна запись — задвоения запуска не бывает.
    @State var pendingGoalLaunch: (message: String, chatID: String?)? = nil
    /// Anchor captured before a history page is prepended. When the anchor row
    /// reports its new content-relative frame, the scroll offset is shifted by
    /// the same delta — the viewport stays visually still (messenger behaviour).
    @State var pendingPaginationAnchor: PaginationAnchor?
    /// Timestamp of the user's last wheel scroll: auto-scroll is suppressed
    /// right after, so reading older messages is never yanked back.
    /// Local AppKit monitor over wheel events. It exists only for the
    /// diagnostics counter (`wheelEventsObserved`) — the chat no longer
    /// auto-scrolls, so there is nothing to suppress (owner directive
    /// 2026-12-03: remove all auto-attachment from the chat).
    /// Ожидающее подтверждение повтора отправки (owner directive
    /// 2026-12-03: перед отправкой спрашиваем).
    @State var retryConfirmation: RetryConfirmation?
    @State var scrollEventMonitor: Any?
    @State var currentUserMessageID: String?
    @State var canLoadOlderMessages = false
    @State var scrolledSessionID: String?
    /// Message to outline after a notification tap jumps to it.
    @State var highlightedMessageID: String?
    @State var highlightClearTask: Task<Void, Never>?
    @State var focusLoadingTask: Task<Void, Never>?
    /// Восстановление черновика из БД в ходу: пока флаг поднят, изменения
    /// текста/вложений не считаются пользовательским вводом и не пишутся
    /// обратно (иначе черновик прошлого чата уехал бы в новый).
    @State var isRestoringDraft = false
    /// Токен подписки `composerInputRequested` (см. ChatPanelView+Draft).
    @State var composerInputObserverToken: NSObjectProtocol?
    @State var isCompacting = false
    /// Task of the automatic compaction that follows a model switch into a
    /// smaller context window. It is kept here so the user can stop it and
    /// so the send path can wait for it before building the history.
    @State var modelSwitchCompactionTask: Task<Void, Never>?
    /// Generation counter of the model-switch compaction. A finished task may
    /// only update the notice it started — a retry must not be overwritten by
    /// the previous attempt.
    @State var modelSwitchCompactionGeneration = 0
    /// Model that was selected before the last switch: the notice names both.
    @State var lastSelectedModel = ""
    @State var activeWebProviderID: String?
    @State var activeWebChatID: String?
    @State var webCatalogRefreshKeys: Set<String> = []
    @State var captchaSolverContext: WebCaptchaSolverContext?
    /// Approval mailbox of the CURRENT web-agent turn: the Allow/Deny card
    /// resolves the pending request through this box.
    @State var activeApprovalBox: WebToolApprovalBox?
    /// Minimap vs half-chat panel (user directive 2026-09-09: minimap by
    /// default, expand on tap). Persisted so the choice survives restarts.
    @AppStorage("mycoder.webBrowserPanelExpanded") var webBrowserPanelExpanded = false
    let sseClient = SSEClient()
    let db = DatabaseManager.shared

    /// Номер пары (вопрос + ответ) для каждой строки фида — ключ кэша
    /// отрендеренных сообщений (см. `ChatPairIndexLogic`).
    private var displayedPairIndices: [String: Int] {
        ChatPairIndexLogic.pairIndices(for: displayMessages)
    }
    
    /// Раскрытый браузер — отдельная вкладка на весь чат. Вынесено в helper,
    /// чтобы не перегружать type checker телом `ChatPanelView`.
    private var showCenteredInput: Bool {
        ChatPanelLayoutLogic.shouldUseCenteredInput(
            messageCount: messageStore.messages.count,
            browserPanelExpanded: webBrowserPanelExpanded,
            hasBrowserPanelConfig: appState.webBrowserPanelConfig != nil)
    }

    @ViewBuilder
    private var expandedBrowserPanel: some View {
        if let panelConfig = appState.webBrowserPanelConfig {
            WebProviderBrowserPanel(
                config: panelConfig,
                isExpanded: true,
                onExpand: { webBrowserPanelExpanded = true },
                onCollapseToMini: { webBrowserPanelExpanded = false },
                onHide: { appState.hideWebBrowserPanel() },
                content: { size in
                    SharedCastPanelHost(store: appState.webBrowserCast, config: panelConfig)
                        .frame(width: size.width, height: size.height)
                },
                fillsChat: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // User directive 2026-09-09: for a web provider the live vendor
            // page is VISIBLE in the chat — a small minimap thumbnail by
            // default (bottom-trailing overlay, expands on tap), or the
            // half-chat panel when expanded. Both show the AntiBrowser cast
            // of the provider's tab, so the page — login, conversation,
            // in-flight stream — survives across requests; switching chats moves the
            // panel to that chat's webview ("another tab of the same site").
            // Non-web providers leave the panel as is.
            if webBrowserPanelExpanded, appState.webBrowserPanelConfig != nil {
                expandedBrowserPanel
            } else if showCenteredInput {
                centeredInputState
            } else {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 16) {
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
                                } else if messageStore.isLoadingOlder {
                                    HStack {
                                        Spacer()
                                        ProgressView().scaleEffect(0.8)
                                        Text(L.t(AppLocalizationKey.locLoadingOlderMessages))
                                            .interfaceFont(size: 12)
                                            .foregroundColor(Color.mimo.textMuted)
                                        Spacer()
                                    }.padding(.vertical, 8)
                                } else if ChatOlderMessagesVisibilityLogic.shouldShow(
                                    hasMoreMessages: messageStore.hasMoreMessages,
                                    windowStart: messageStore.windowStart,
                                    messageCount: messageStore.messages.count,
                                    hasSession: appState.selectedSession != nil) {
                                    Button(L.t(AppLocalizationKey.locLoadingOlderMessages)) {
                                        loadOlderMessages(proxy: proxy)
                                    }
                                    .buttonStyle(HandCursorButtonStyle())
                                    .interfaceFont(size: 12, weight: .medium)
                                    .foregroundColor(Color.mimo.cyan)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .onAppear {
                                        guard canLoadOlderMessages else { return }
                                        loadOlderMessages(proxy: proxy)
                                    }
                                }
                                
                                ForEach(Array(displayMessages.enumerated()), id: \.element.id) { index, message in
                                    if let separator = workedSeparator(before: index, in: displayMessages) {
                                        WorkedTimeSeparator(label: separator)
                                    }
                                    
                                    MessageRow(
                                        message: message,
                                        projectRoot: appState.toolWorkingDirectory,
                                        sessionID: messageStore.currentSessionID,
                                        pairIndex: displayedPairIndices[message.id],
                                        isHighlighted: message.id == highlightedMessageID
                                    )
                                        .equatable()
                                        .id(message.id)
                                        .chatRowFrameReporter(
                                            id: message.id,
                                            isUser: message.role == .user,
                                            isLatest: message.id == displayMessages.last?.id
                                        )
                                }

                                // Живой индикатор генерации в самом чате:
                                // строка состояния далеко внизу, а чат при
                                // ожидании модели не должен выглядеть
                                // зависшим (owner request 2026-12-03).
                                if visibleSessionIsStreaming {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .controlSize(.small)
                                            .scaleEffect(0.7)
                                        Text(L.t(AppLocalizationKey.statusBarGenerating))
                                            .interfaceFont(size: 12)
                                            .foregroundColor(Color.mimo.brand)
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

                                // Second attachment point for the scroll bridge:
                                // this one lives INSIDE the lazy content near
                                // the bottom sentinel, so it is materialized
                                // whenever the chat is pinned to the bottom
                                // (where the auto-scroll and wheel behavior are
                                // reproduced). The outer .background probe is
                                // the always-present fallback.
                                ChatScrollProbe()
                                    .frame(width: 0, height: 0)
                            }
                            .padding(.top, 16)
                            // Ровно 20% вьюпорта: newest-строка садится на
                            // линию 80%, а followed-offset совпадает с
                            // настоящим низом документа (owner directive
                            // 2026-12-03). 36 pt сверх этого были багом.
                            .padding(.bottom, ChatScrollLogic.bottomContentPadding(
                                viewportHeight: chatViewportHeight))
                            // Кадры строк считаются в content-пространстве:
                            // они не меняются при скролле, поэтому preference
                            // не дёргает вью на каждом кадре.
                            .coordinateSpace(name: ChatScrollSpace.content)
                        }
                        .chatScrollSpaceReporter()
                        .onPreferenceChange(ChatViewportFrameKey.self) { frame in
                            // Высота вьюпорта нужна нижнему запасу 20%.
                            // Preference меняется только при изменении размера
                            // окна, а не на каждом скролле. Без этого
                            // потребителя `chatViewportHeight` оставался 0 до
                            // первого скролл-события, и запас был 36 pt вместо
                            // 20% (найдено живой проверкой 2026-12-03).
                            guard frame.height > 0,
                                  abs(frame.height - chatViewportHeight) > 0.5 else { return }
                            chatViewportHeight = frame.height
                        }
                        .background(
                            // Live scroll diagnostics: the probe climbs to the
                            // enclosing NSScrollView and registers it with the
                            // bridge for /api/scroll. It lives OUTSIDE the
                            // LazyVStack so it exists even when the lazy stack
                            // has no visible rows.
                            ChatScrollProbe()
                                .frame(width: 0, height: 0)
                        )
                        .onPreferenceChange(ChatRowFrameKey.self) { value in
                            handleUserRowFrames(value)
                        }
                        .onChange(of: ChatScrollLogic.revision(messages: displayMessages)) { _ in
                            updateCurrentVisibleUserMessage()
                        }
                        .onChange(of: messageStore.currentSessionID) { newID in
                            handleSessionChange(newID, proxy: proxy)
                        }
                        .onChange(of: appState.messageFocusRequest?.token) { _ in
                            applyPendingMessageFocus(proxy: proxy)
                        }
                        .onChange(of: messageStore.loadedSessionID) { _ in
                            applyPendingMessageFocus(proxy: proxy)
                        }
                        .onChange(of: messageText) { _ in
                            saveDraftImmediately()
                        }
                        .onAppear {
                            // Вложения пишутся в черновик тем же путём, что и
                            // текст: каждое изменение стора — сразу в БД.
                            attachmentStore.onChange = { saveDraftImmediately() }
                            installComposerInputObserver()
                            installScrollWheelMonitor()
                            scrollToBottomOnAppear(proxy: proxy)
                            applyPendingMessageFocus(proxy: proxy)
                            ChatScrollBridge.shared.registerAnchorJumper { id, anchor in
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo(id, anchor: anchor)
                                }
                            }
                            // Один AppKit-наблюдатель вместо трёх
                            // GeometryReader-preferences на каждый кадр.
                            ChatScrollBridge.shared.onScroll = { snapshot in
                                applyScrollSnapshot(snapshot, proxy: proxy)
                            }
                            applyScrollSnapshot(ChatScrollBridge.shared.currentSnapshot(), proxy: proxy)
                        }
                        .onDisappear {
                            attachmentStore.onChange = nil
                            removeComposerInputObserver()
                            removeScrollWheelMonitor()
                            ChatScrollBridge.shared.onScroll = nil
                            ChatScrollBridge.shared.clearAnchorJumper()
                            ChatScrollBridge.shared.detach()
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if ChatScrollLogic.showsScrollToBottomButton(
                                isBottomVisible: isChatBottomVisible,
                                messageCount: displayMessages.count
                            ) {
                                ScrollToBottomButton {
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
                        .overlay(alignment: .trailing) {
                            UserMessageNavigator(
                                entries: messageStore.navigatorIndex,
                                currentMessageID: currentUserMessageID
                            ) { messageID in
                                jumpToNavigatorMessage(messageID, proxy: proxy)
                            }
                            .padding(.trailing, 12)
                        }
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

                    BottomInputBar(
                        messageText: $messageText,
                        onSend: sendMessage,
                        onStop: stopGeneration,
                        isLoading: visibleSessionIsStreaming,
                        attachmentStore: attachmentStore,
                        showFilePicker: $showFilePicker,
                        messageQueue: messageQueue,
                        contextUsage: currentContextUsage,
                        isCompilingContext: appState.isCompilingContext,
                        contextPreparationStage: appState.contextPreparationStage,
                        isLoadingMessages: messageStore.isLoadingMessages,
                        maxTextHeight: ComposerHeightLogic.maxHeight(panelHeight: panelHeight),
                        lastAssistantText: lastFinishedAssistantText,
                        onForceSendQueued: forceSendQueued,
                        onEditQueued: editQueuedMessage
                    )
                }
            }
        }
        .background(Color.mimo.background)
        // Высота панели нужна только для потолка роста поля ввода
        // (`ComposerHeightLogic`). Пробник живёт в background и не участвует
        // в layout, поэтому не создаёт цикл «поле выросло → панель измерилась».
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { panelHeight = proxy.size.height }
                    .onChange(of: proxy.size.height) { panelHeight = $0 }
            }
        )
        .overlay(alignment: .bottomTrailing) {
            // PiP занимает 20% ширины и высоты чата; тап открывает браузер
            // вкладкой на весь чат. Webview пула остаётся живым в обоих режимах.
            GeometryReader { chatArea in
                if !webBrowserPanelExpanded,
                   let panelConfig = appState.webBrowserPanelConfig,
                   WebProviderStore.load().contains(where: { $0.id == panelConfig.providerID }) {
                    WebProviderBrowserPanel(
                        config: panelConfig,
                        isExpanded: false,
                        onExpand: { webBrowserPanelExpanded = true },
                        onCollapseToMini: { webBrowserPanelExpanded = false },
                        onHide: { appState.hideWebBrowserPanel() },
                        content: { size in
                            SharedCastPanelHost(store: appState.webBrowserCast, config: panelConfig)
                                .frame(width: size.width, height: size.height)
                        },
                        miniSize: BrowserPanelLayoutLogic.miniSize(
                            chatWidth: chatArea.size.width,
                            chatHeight: chatArea.size.height)
                    )
                    // Окно можно перетащить мышью в любое место чата.
                    .movableBrowserMinimap(in: chatArea.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, BrowserPanelLayoutLogic.miniTrailingInset)
                    .padding(.bottom, BrowserPanelLayoutLogic.miniBottomInset)
                    .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .alert(L.t(AppLocalizationKey.locResendTitle), isPresented: Binding(
            get: { retryConfirmation != nil },
            set: { if !$0 { retryConfirmation = nil } }
        )) {
            Button(L.t(AppLocalizationKey.locCancel), role: .cancel) { retryConfirmation = nil }
            Button(L.t(AppLocalizationKey.locResendConfirm)) { confirmRetrySend() }
        } message: {
            Text(retryConfirmation?.prompt ?? "")
        }
        .sheet(item: $captchaSolverContext) { context in
            WebCaptchaSolverView(context: context)
        }
        .onChange(of: appState.selectedSession?.id) { newSessionID in
            handleSelectedSessionChange(newSessionID)
        }
        .onChange(of: appState.selectedWorkspace?.path) { _ in
            // M1: switching project changes which project-default routing
            // applies, so reload configuration + journal for the new root.
            reloadModelRouting()
        }
        .onChange(of: appState.appTheme) { _ in
            // Rows re-render through the colorScheme environment; refresh the
            // prewarm profile too, otherwise messages loaded after a theme
            // switch would prewarm the old palette.
            prepareMarkdownPrewarmProfile()
        }
        .onChange(of: appState.effectiveSelectedModel()) { newModel in
            handleModelSwitch(to: newModel)
        }
        .onChange(of: appState.isLoading) { loading in
            if !loading {
                messageQueue.processNext()
                flushPendingSpecNodePrompt()
                // Цель стартует только на пустой очереди (директива
                // 2026-12-05) — не поверх только что завершённого хода.
                flushPendingGoalLaunch()
            }
        }
        .onChange(of: messageStore.streamingSessionIDs) { _ in
            syncBackgroundActivity()
        }
        .onChange(of: appState.pendingQuestionRequest) { _ in
            syncBackgroundActivity(); handleOrchestratorQuestion()
        }
        .onChange(of: appState.pendingSpecNodePrompt?.id) { _ in
            flushPendingSpecNodePrompt()
        }
        .onChange(of: messageStore.loadedSessionID) { sessionID in
            handleLoadedSessionChange(sessionID)
        }
        .onChange(of: messageStore.loadingSessionID) { newID in
            appState.loadingChatSessionID = newID
            flushPendingSpecNodePrompt()
        }
        .onAppear {
            handleViewAppear()
        }
        .onReceive(NotificationCenter.default.publisher(for: .editMessage)) { notification in
            editMessageFromNotification(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .resendMessage)) { notification in
            resendMessageFromNotification(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .retryMessage)) { notification in
            guard let messageID = notification.userInfo?["messageId"] as? String else { return }
            retryAssistantMessage(messageID: messageID)
        }
        .onReceive(NotificationCenter.default.publisher(for: .rollbackRequested)) { notification in
            handleRollbackRequest(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .stopGeneration)) { _ in
            stopGeneration()
        }
        .onReceive(NotificationCenter.default.publisher(for: .apiSendRequested)) { notification in
            handleAPISendRequest(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .apiCompactionControlRequested)) { notification in
            handleAPICompactionControl(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .submitPlanQuestionAnswers)) { notification in
            guard let answers = notification.userInfo?["answers"] as? [[String]] else { return }
            submitQuestionAnswers(answers)
        }
        .onReceive(NotificationCenter.default.publisher(for: .localToolApprovalResolved)) { notification in
            handleLocalToolApprovalResolved(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .webToolApprovalResolved)) { notification in
            handleWebToolApprovalResolved(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: .copyEntireChat)) { _ in
            copyEntireChat()
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportChat)) { notification in
            guard let raw = notification.userInfo?["variant"] as? String,
                  let variant = ChatExportVariant(rawValue: raw) else { return }
            exportChat(variant: variant)
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            handleImportedFiles(result)
        }
    }



}

