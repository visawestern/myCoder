import SwiftUI
import AppKit

import MyCoderServices

/// - Input: `parts`; `result`; `callID` — какой вызов обновить.
/// - Output: части, где результат вызова заменён.
/// - What: находит toolCall с нужным id и подставляет новый результат.
/// - Dependencies: `MessagePartContent`.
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
package struct ComposerDraftSnapshot {
    package let text: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]

    package var isEmpty: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && files.isEmpty
            && images.isEmpty
    }
}

package struct ChatPanelView: View {
    #if DEBUG
    /// Final feed selected for the scroll view, including the very first body.
    package var didPresentFeed: (([String]) -> Void)?
    package var mountedLocalComposerFixture: MountedLocalComposerFixture?
    package var mountedOrdinaryPartialFailureProbe: MountedOrdinaryPartialFailureProbe?
    #endif
    @EnvironmentObject package var appState: AppState
    @Environment(\.chatExportWindowID) package var chatExportWindowID
    @Environment(\.passiveTextPoolOwnerID) package var passiveScrollSceneID
    @Environment(\.workspacePassiveScrollHandle) private var workspacePassiveScrollHandle
    @State private var passiveScrollScope = WorkspacePassiveScrollScope()
    @Environment(\.passiveTextPoolReturnAuthorization) package var passiveStructuralPoolAuthorization
    @Environment(AppUIServices.self) package var passiveStructuralUIServices: AppUIServices?
    @Environment(WorkspaceRenderedRowsPresentation.self) package var workspaceRenderedRows: WorkspaceRenderedRowsPresentation?
    @Environment(WorkspacePassiveVisualHistoryPresentation.self) package var workspacePassiveVisualHistory: WorkspacePassiveVisualHistoryPresentation?
    @Environment(WorkspacePanelVisibilityPresentation.self) package var workspacePanelVisibility: WorkspacePanelVisibilityPresentation?
    @Environment(WorkspaceSceneSelectionPresentation.self) var composerCommandSceneSelection: WorkspaceSceneSelectionPresentation?
    @State package var passiveVisualHistoryRequest: PassiveVisualHistoryRequest?
    @StateObject package var messageStore: MessageStore
    @StateObject package var messageQueue = MessageQueue()
    @StateObject package var attachmentStore = MessageAttachmentStore()
    @State package var messageText = ""
    @State var pointGuidePreferenceOverride: PointGuideDraft?
    @State package var stashedComposerDraft: ComposerDraftSnapshot?
    @State package var restoreStashedDraftAfterSend = false
    @State package var composerHoldsQueuedMessage = false
    /// Chat whose queued message is open in the composer (F34).
    @State package var queuedEditSessionID: String?
    @State package var showFilePicker = false
    @State package var streamingText = ""
    @State package var currentAssistantMessageID: String?
    /// The panel's buffer belongs to an exact attempt, not just to a reusable message ID.
    @State package var currentAssistantTurn: TurnPhaseCenter.Turn?
    @State package var currentTask: Task<Void, Never>?
    @State var pendingComposerLaunch: ComposerLaunchReceipt?
    @State var heldComposerDrafts: [ComposerLaunchReceipt.HeldDraft] = []
    @State package var previousSessionID: String?
    @State package var isChatBottomVisible = true
    /// Offset прошлого снапшота и заморозка активного сообщения навигатора.
    /// Класс, а не `@State`-значения: тик скролла не перерисовывает панель (C4).
    @State package var scrollTracking = ChatScrollTracking()
    /// Passive last native clip receipt; never publishes per-scroll state.
    @State package var passiveScrollRemountLedger = PassiveChatRemountLedger()
    @State package var passiveStructuralRuntime = PassiveStructuralPanelRuntime()
    @State package var passiveOrdinaryPrepend = PassiveOrdinaryPrependRuntime()
    @State package var passiveLazyPrepend = PassiveLazyPrependRuntime()
    @State var inlineHistory = OrdinaryInlineHistory()
    @State package var ordinaryLatestTenPending: OrdinaryLatestTenPending?
    @State package var ordinaryLatestTenWitness: PassiveOrdinaryLatestTenNavigation.Witness?
    @State package var ordinaryLatestTenRecovery: OrdinaryLatestTenRecoveryInput?
    @State package var passiveLazyStructural = PassiveLazyStructuralPanelRuntime()
    @State package var passiveStructuralPublicationPulse = UUID()
    @State package var passiveStructuralIdleWakeID: UUID?
    @State package var passiveLazyIdleWakeID: UUID?
    /// Persistent content-space frames of loaded rows (merged, never replaced,
    /// so off-screen rows keep their last known position for the navigator).
    @State package var chatRowFrames: [String: CGRect] = [:]
    /// Latest assistant row bottom in content coordinates. Unlike a document
    /// maximum this anchor remains valid when streamed text is replaced by a
    /// much shorter tool card.
    @State package var latestContentBottom: CGFloat = 0
    /// Viewport measured once by the existing AppKit bridge; used only to size
    /// the streaming follow tail, not for per-frame SwiftUI preferences.
    @State package var chatViewportHeight: CGFloat = 0
    /// Высота всей панели чата. Нужна только для потолка роста поля ввода:
    /// поле не должно включать внутреннюю прокрутку на пятой строке.
    @State package var panelHeight: CGFloat = 0
    /// Отложенный запуск цели: чат был занят, поэтому стартовый промпт ждёт
    /// пустой очереди. Одна запись — задвоения запуска не бывает.
    @State package var pendingGoalLaunch: (message: String, chatID: String?)? = nil
    /// Timestamp of the user's last wheel scroll: auto-scroll is suppressed
    /// right after, so reading older messages is never yanked back.
    /// Local AppKit monitor over wheel events. It exists only for the
    /// diagnostics counter (`wheelEventsObserved`) — the chat no longer
    /// auto-scrolls, so there is nothing to suppress (owner directive
    /// 2026-12-03: remove all auto-attachment from the chat).
    /// Ожидающее подтверждение повтора отправки (owner directive
    /// 2026-12-03: перед отправкой спрашиваем).
    @State package var retryDialog = ChatRetryDialog()
    /// Текст карточки «провайдер режет ответы» (п. 1.1).
    @State package var outputLimitWarningMessage: String?
    @State package var outputLimitModelParametersScope: ModelParametersOpenScope?
    /// Сигнал «переподключить сейчас» для стрима и текст карточки тишины (п. 1.3).
    @State package var streamReconnectSignal = StreamReconnectSignal()
    @State package var silenceReconnectMessage: String?
    @State package var scrollEventMonitor: Any?
    @State package var currentUserMessageID: String?
    @State package var scrolledSessionID: String?
    /// Message to outline after a notification tap jumps to it.
    @State package var highlightedMessageID: String?
    @State package var highlightClearTask: Task<Void, Never>?
    @State package var focusLoadingTask: Task<Void, Never>?
    /// A fresh measurement nonce requests geometry from the one explicit target only.
    @State package var focusGeometryRequest: UUID?
    @State package var focusLandingAuthority: FocusLandingAuthority?
    /// Восстановление черновика из БД в ходу: пока флаг поднят, изменения
    /// текста/вложений не считаются пользовательским вводом и не пишутся
    /// обратно (иначе черновик прошлого чата уехал бы в новый).
    @State package var isRestoringDraft = false
    @State package var draftComposerSessionID: String?
    // Retain the editor/read identity after completion without retaining draft data.
    @State var draftEditorEpoch = UUID()
    // A pending asynchronous read is not the synchronous restoration flag.
    @State var pendingDraftHydration: DraftHydrationReceipt?
    @State var unresolvedDraftHydration: DraftHydrationReceipt?
    @State package var hydratedDraft: ChatDraftWriter.Snapshot?
    @State package var draftWriteFailedSessionID: String?
    /// Токен подписки `composerInputRequested` (см. ChatPanelView+Draft).
    @State package var composerInputObserverToken: NSObjectProtocol?
    @State package var isCompacting = false
    /// Task of the automatic compaction that follows a model switch into a
    /// smaller context window. It is kept here so the user can stop it and
    /// so the send path can wait for it before building the history.
    @State package var modelSwitchCompactionTask: Task<Void, Never>?
    /// Generation counter of the model-switch compaction. A finished task may
    /// only update the notice it started — a retry must not be overwritten by
    /// the previous attempt.
    @State package var modelSwitchCompactionGeneration = 0
    /// Model that was selected before the last switch: the notice names both.
    @State package var lastSelectedModel = ""
    @State package var webCatalogRefreshKeys: Set<String> = []
    @State package var captchaSolverContext: WebCaptchaSolverContext?
    /// Approval mailbox of the CURRENT web-agent turn: the Allow/Deny card
    /// resolves the pending request through this box.
    @State package var activeApprovalBox: WebToolApprovalBox?
    /// Minimap vs half-chat panel (user directive 2026-09-09: minimap by
    /// default, expand on tap). Persisted so the choice survives restarts.
    @AppStorage("mycoder.webBrowserPanelExpanded") package var webBrowserPanelExpanded = false
    package let sseClient = SSEClient()

    private let didEvaluateFeedBody: ((String?) -> Void)?

    /// A real scene must have its own matching handle. Only a direct mount
    /// without either scene marker may explicitly retain the fixture fallback.
    package var passiveScrollHandle: PassiveChatScrollHandle {
        passiveScrollScope.resolve(sceneID: passiveScrollSceneID, injected: workspacePassiveScrollHandle)
    }

    @MainActor
    package init(databaseBridge: DatabaseBridge, historyTurnPhases: TurnPhaseCenter? = nil) {
        _messageStore = StateObject(wrappedValue: MessageStore(
            bridge: databaseBridge, historyTurnPhases: historyTurnPhases
        ))
        didEvaluateFeedBody = nil
    }

    @MainActor
    /// - Input: isolated store and a non-observable body probe for native acceptance.
    /// - Output: the same chat panel and feed as the application initializer.
    /// - What: lets a mounted native test append a message and count real feed evaluations.
    /// - Dependencies: MessageStore, StateObject.
    package init(messageStore: MessageStore, didEvaluateFeedBody: @escaping (String?) -> Void) {
        _messageStore = StateObject(wrappedValue: messageStore)
        self.didEvaluateFeedBody = didEvaluateFeedBody
    }

    /// Раскрытый браузер — отдельная вкладка на весь чат. Вынесено в helper,
    /// чтобы не перегружать type checker телом `ChatPanelView`.
    private var showCenteredInput: Bool {
        ChatPanelLayoutLogic.shouldUseCenteredInput(
            messageCount: messageStore.messages.count,
            browserPanelExpanded: webBrowserPanelExpanded,
            hasBrowserPanelConfig: appState.webBrowserPanelConfig != nil)
    }

    package var body: some View {
        #if DEBUG
        if let probe = mountedOrdinaryPartialFailureProbe {
            let _ = probe.capture(self)
            Color.clear.onAppear { probe.capture(self) }
        } else if let fixture = mountedLocalComposerFixture {
            // Mount real composer DynamicProperties without constructing the
            // full feed, model pickers, global input observers or palette.
            let _ = fixture.capture(self)
            Color.clear
                .onAppear { fixture.capture(self) }
                .onChange(of: workspacePanelVisibility?.livePresentationID) { _, _ in fixture.capture(self) }
        } else {
            ordinaryBody
        }
        #else
        ordinaryBody
        #endif
    }

    @ViewBuilder
    private var ordinaryBody: some View {
        // Один снимок фида на проход раскладки: сообщения, пары и паузы.
        // Внутри `ForEach` эти значения обязаны быть готовыми — иначе
        // каждая строка заново пересобирает весь фид (фриз 2026-12-07).
        let passiveCapture = PassiveChatDisplayCapture(
            chatID: messageStore.currentSessionID, projectRoot: appState.toolWorkingDirectory)
        let feed = ChatFeedRenderLogic.snapshot(from: messageStore.messages)
        let _ = didEvaluateFeedBody?(feed.lastMessageID)
        // Тело разбито на отдельные функции с явными типами (owner
        // 2026-12-12): одна длинная цепочка модификаторов вызывала
        // type-check timeout компилятора (`.alert`, затем `.sheet`).
        let column = VStack(spacing: 0) {
            // User directive 2026-09-09: for a web provider the live vendor
            // page is VISIBLE in the chat — a small minimap thumbnail by
            // default (bottom-trailing overlay, expands on tap), or the
            // half-chat panel when expanded. Both show the AntiBrowser cast
            // of the provider's tab, so the page — login, conversation,
            // in-flight stream — survives across requests; switching chats moves the
            // panel to that chat's webview ("another tab of the same site").
            // Non-web providers leave the panel as is.
            if webBrowserPanelExpanded, appState.webBrowserPanelConfig != nil {
                let _ = noteFreshBodyWithoutOrdinaryFeed(canonical: feed, capture: passiveCapture)
                let _ = passiveOrdinaryPrepend.suspend()
                let _ = passiveLazyPrepend.suspend()
                let _ = passiveLazyStructural.discard(native: passiveLazyPrepend)
                expandedBrowserPanel
            } else if showCenteredInput {
                let _ = noteFreshBodyWithoutOrdinaryFeed(canonical: feed, capture: passiveCapture)
                let _ = passiveOrdinaryPrepend.suspend()
                let _ = passiveLazyPrepend.suspend()
                let _ = passiveLazyStructural.discard(native: passiveLazyPrepend)
                centeredInputState
            } else {
                let structural = structuralPresentation(canonical: feed, capture: passiveCapture)
                let ordinary = ordinaryPrependPresentation(canonical: feed, structuralStamp: structural.stamp)
                chatColumn(feed: structural.feed, canonicalFeed: feed, passiveCapture: passiveCapture,
                           structuralStamp: structural.stamp, ordinaryPrepend: ordinary)
            }
        }
        let framed = chatPanelChrome(column.safeAreaInset(edge: .bottom, spacing: 0) {
            draftSavingWarning
        })
        let presented = chatPresentations(framed)
        let observed = chatNotificationObserversB(
            chatNotificationObserversA(
                chatSessionObserversB(
                    chatSessionObserversA(presented))))
        observed.onReceive(messageStore.objectWillChange) { _ in
            let previous = passiveStructuralRuntime.sourceRevision
            passiveStructuralRuntime.sourceChanged()
            passiveLazyStructural.discard(native: passiveLazyPrepend)
            ordinaryPrependSourceChanged(previousRevision: previous, revision: passiveStructuralRuntime.sourceRevision)
        }
        .onReceive(messageStore.openingNavigatorMetadataChanges) { publication in
            guard messageStore.isCurrentOpeningNavigatorMetadata(publication) else { return }
            // Only the index changed: redraw its overlay/ready state without
            // retiring genuine native reading or canonical source authority.
            passiveStructuralPublicationPulse = publication.id
        }
        .onChange(of: passiveStructuralIdleWakeID) { _, wake in
            if let wake { handleStructuralIdleWake(wake) }
        }
        .onChange(of: passiveLazyIdleWakeID) { _, wake in
            if let wake { handleLazyIdleWake(wake) }
        }
    }
}
