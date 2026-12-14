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
    /// Chat whose queued message is open in the composer (F34).
    @State var queuedEditSessionID: String?
    @State var showFilePicker = false
    /// Консоль генерации чата со звёздочки у индикатора «Генерация».
    @State var showGenerationLog = false
    @State var streamingText = ""
    @State var currentAssistantMessageID: String?
    @State var currentTask: Task<Void, Never>?
    @State var previousSessionID: String?
    @State var isChatBottomVisible = true
    /// Offset прошлого снапшота и заморозка активного сообщения навигатора.
    /// Класс, а не `@State`-значения: тик скролла не перерисовывает панель (C4).
    @State var scrollTracking = ChatScrollTracking()
    /// Persistent content-space frames of loaded rows (merged, never replaced,
    /// so off-screen rows keep their last known position for the navigator).
    @State var chatRowFrames: [String: CGRect] = [:]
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

    /// Раскрытый браузер — отдельная вкладка на весь чат. Вынесено в helper,
    /// чтобы не перегружать type checker телом `ChatPanelView`.
    private var showCenteredInput: Bool {
        ChatPanelLayoutLogic.shouldUseCenteredInput(
            messageCount: messageStore.messages.count,
            browserPanelExpanded: webBrowserPanelExpanded,
            hasBrowserPanelConfig: appState.webBrowserPanelConfig != nil)
    }

    var body: some View {
        // Один снимок фида на проход раскладки: сообщения, пары и паузы.
        // Внутри `ForEach` эти значения обязаны быть готовыми — иначе
        // каждая строка заново пересобирает весь фид (фриз 2026-12-07).
        let feed = ChatFeedRenderLogic.snapshot(from: messageStore.messages)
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
                expandedBrowserPanel
            } else if showCenteredInput {
                centeredInputState
            } else {
                chatColumn(feed: feed)
            }
        }
        let framed = chatPanelChrome(column)
        let presented = chatPresentations(framed)
        let observed = chatNotificationObserversB(
            chatNotificationObserversA(
                chatSessionObserversB(
                    chatSessionObserversA(presented))))
        observed
    }
}

