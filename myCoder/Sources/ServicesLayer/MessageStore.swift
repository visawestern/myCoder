import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
/// Message feed of one chat panel.
///
/// The store keeps **one feed per session** instead of a single array. That is
/// what makes a background model turn possible: the turn keeps writing into
/// its own chat's feed while the user reads another chat, and switching back
/// shows everything that streamed meanwhile. Writes are routed by message id,
/// so a chunk that arrives after the user switched chats still lands in the
/// conversation it belongs to — and is saved to that conversation's database.
@MainActor
package class MessageStore: ObservableObject {
    /// Loaded state of one conversation.
    ///
    /// A feed is normally the newest tail, but a navigator jump can replace it
    /// with a window in the middle of the chat. `windowStart` is the global
    /// position of `messages.first`; `hasMoreMessages` means older rows exist,
    /// `hasNewerMessages` means newer rows exist below the window.
    package struct SessionFeed {
        package var messages: [Message] = []
        package var hasMoreMessages = true
        package var hasNewerMessages = false
        package var historyLimit = MessageHistoryPaginationLogic.initialLimit
        package var olderUserMessageCount = 0
        /// 0-based position of `messages.first` in the whole session, when the
        /// feed came from the local database. `nil` for server-only feeds.
        package var windowStart: Int?
        /// Every user message of the session, numbered 1…n. Built once per
        /// chat load and kept in memory, independent of the loaded page.
        package var navigatorIndex: [UserMessageIndexEntry] = []
        var navigatorPresentation: NavigatorPresentation = .legacy
        /// Живые стримы, вытесненные прыжком навигатора из видимого окна
        /// (F-R7-2): `update(id:)` находит их здесь; loadFromDatabase и
        /// resetToTail возвращают их поверх DB-копий. В пагинацию и
        /// windowStart не участвуют.
        package var detachedStreaming: [Message] = []
    }

    /// A row's history action belongs to one visit, even on A → B → A.
    package private(set) var partsHydrationVisitID = UUID()

    /// Session currently shown by the panel. Changing it swaps the visible
    /// feed and leaves every other feed untouched.
    @Published package var currentSessionID: String? {
        didSet {
            if oldValue != currentSessionID {
                partsHydrationVisitID = UUID()
                cancelOpeningNavigatorRead()
                objectWillChange.send()
                // W1: ушедший из вида чат больше не на экране — его голову
                // можно срезать до окна, не двигая ничьих строк.
                if let oldValue { prune(oldValue) }
            }
        }
    }

    @Published package var isLoadingOlder = false
    /// Страница из локальной базы читается в фоне (P1). Не `@Published`:
    /// флаг лишь отсекает повторный запуск и не должен перерисовывать ленту.
    package var isPagingOlder = false
    /// Session whose history load is in flight. A dedicated ID (instead of a
    /// plain Bool) prevents a slow, superseded load from clearing the loader
    /// of the session the user switched to afterwards.
    @Published package var loadingSessionID: String?
    /// Session whose history is fully applied. A one-shot prompt for a new
    /// spec-node chat waits for this instead of racing the async load.
    @Published package var loadedSessionID: String?
    /// Sessions with a message that is still streaming. The sidebar reads this
    /// to show an activity indicator for chats the user is not looking at.
    @Published package private(set) var streamingSessionIDs: Set<String> = []

    package var isLoadingMessages: Bool {
        loadingSessionID != nil
    }

    package var feeds: [String: SessionFeed] = [:]
    package let maxVisible: Int
    package let pruneBuffer: Int

    // Database integration. Production uses the shared bridge; tests inject
    // a deterministic implementation of the narrow protocol above.
    /// The phase source of the same app window that supplies the history bridge.
    let historyTurnPhases: TurnPhaseCenter?
    private let injectedBridge: MessageHistoryBridging?
    package var dbBridge: MessageHistoryBridging {
        injectedBridge ?? DatabaseBridge.shared
    }

    /// Root used to resolve relative file paths while pre-rendering markdown
    /// in the background. Set by the chat panel (it knows the workspace).
    package var markdownPrewarmProjectRoot: String? = nil

    /// Кэш строк ленты окна (книга, п. 3.4: раньше — общий синглтон).
    /// Ставит панель чата вместе с профилем прогрева; до этого засев
    /// готовых строк пропускается — строка соберётся сама при показе.
    package var renderedRows: RenderedMessageStore?

    /// Render profile used for prewarming. It must match the profile the chat
    /// rows actually pass to `SelectableMarkdownTextView` (scaled font, theme,
    /// code settings), otherwise every prewarmed entry is a cache miss.
    package var markdownPrewarmFontSize: CGFloat = 14
    package var markdownPrewarmTextColor: Color
    package var markdownPrewarmCodeSettings: CodeDisplaySettings = .default
    package var markdownPrewarmIsLightInterface: Bool

    /// Only the newest prewarm pass matters (each one covers the whole visible
    /// feed); cancelling the previous task avoids piling up work on refreshes.
    private var markdownPrewarmTask: Task<Void, Never>?
    /// Параллельный преварм строк рендера (S1f): строит RenderedRowData
    /// вне главного потока и сеет кэш, чтобы строки при скролле/открытии
    /// не разбирались на главном потоке.
    package var renderedPrewarmTask: Task<Void, Never>?

    /// Стриминговые обновления пишутся в БД через троттлер, а не на каждый
    /// чанк (подробности — в `StreamingMessageWriter`). Инъекция нужна тестам.
    package var streamingWriter: StreamingMessageWriter!

    /// Kept in sync with the chat's bottom anchor. While the user reads old
    /// history the head is never trimmed (rows must not vanish under the
    /// cursor); once the feed is pinned to the bottom again the window is
    /// trimmed back to `maxVisible` (W1, owner 2026-12-12: Telegram-like
    /// window instead of the whole session in memory).
    package var isPinnedToBottom = true {
        didSet {
            if isPinnedToBottom && !oldValue {
                pruneIfNeeded()
            }
        }
    }

    /// W1: called right before older rows are inserted at the TOP of the
    /// visible feed. The chat arms the scroll anchor here so the visible
    /// rows stay exactly where they are.
    package var onWillPrependOlder: (() -> Void)?
    /// S2: time of the last streaming publish and whether a trailing one is
    /// scheduled (see `publishChange(coalescing:)`).
    package var lastStreamingPublishAt: TimeInterval = 0
    package var isStreamingPublishScheduled = false

    /// The visible chat owns only one network history request. A new visit
    /// to the same ID must not accept the completion from its earlier visit.
    @MainActor package var openingHistory: Task<Void, Never>?
    @MainActor package var openingHistoryID: UUID?
    /// Optional navigator work does not own the visibility of the history rows.
    var openingNavigatorRead: Task<Void, Never>?
    var openingNavigatorMutationID = UUID()

    package init(maxVisible: Int = 100,
         pruneBuffer: Int = 30,
         streamingWriter: StreamingMessageWriter? = nil,
         bridge: MessageHistoryBridging? = nil,
         historyTurnPhases: TurnPhaseCenter? = nil,
         initialRenderAppearance: (textColor: Color, isLightInterface: Bool)? = nil) {
        // Explicit synthetic appearance avoids consulting process theme defaults.
        // Existing callers retain exactly the former default color and theme.
        self.markdownPrewarmTextColor = initialRenderAppearance?.textColor ?? Color.mimo.textPrimary
        self.markdownPrewarmIsLightInterface = initialRenderAppearance?.isLightInterface ?? Color.mimo.isLightTheme
        self.historyTurnPhases = bridge == nil ? nil : historyTurnPhases
        self.injectedBridge = bridge
        self.maxVisible = maxVisible
        self.pruneBuffer = pruneBuffer
        self.streamingWriter = streamingWriter ?? StreamingMessageWriter { [weak self] message, sessionID in
            self?.saveHistoryMessage(message, sessionID: sessionID)
        }
    }

    // MARK: - Visible feed accessors

    package var visibleKey: String {
        currentSessionID ?? ""
    }

    /// - Input: the DB bridge owned by the window requesting the export.
    /// - Output: visible messages only if this feed has the exact same owner.
    /// - What: rejects a retained or unbound feed without resolving a shared DB.
    /// - Dependencies: injectedBridge, messages.
    package func exportSnapshot(ownedBy bridge: DatabaseBridge) -> [Message]? {
        guard injectedBridge === bridge else { return nil }
        return messages
    }

    /// - Input: row ID, captured visit and session, database bridge of the requesting panel.
    /// - Output: none; publishes only newly read presentation parts.
    /// - What: hydrates the exact visible history row, never an active or detached message and never a SQLite write.
    /// - Dependencies: `injectedBridge`, `loadOwnedHeavyParts`, `fillHeavyPartPlaceholders`.
    @MainActor
    package func hydrateVisibleMessageParts(messageID: String, sessionID: String, visitID: UUID,
                                            ownedBy bridge: DatabaseBridge) {
        guard !Task.isCancelled, injectedBridge === bridge, !sessionID.isEmpty,
              currentSessionID == sessionID, partsHydrationVisitID == visitID,
              let index = feeds[sessionID]?.messages.firstIndex(where: { $0.id == messageID }),
              let source = feeds[sessionID]?.messages[index],
              !source.isStreaming, source.role != .assistant || source.isFinished,
              let stored = bridge.loadOwnedHeavyParts(for: source, sessionID: sessionID),
              DatabaseBridge.fillHeavyPartPlaceholders(current: source.parts, stored: stored) != nil else { return }
        objectWillChange.send()
        // A synchronous observer can replace the visible row even here. Do
        // not use the former offset or replace parts that it just populated.
        guard !Task.isCancelled, currentSessionID == sessionID, partsHydrationVisitID == visitID,
              let currentIndex = feeds[sessionID]?.messages.firstIndex(where: { $0.id == messageID }),
              let current = feeds[sessionID]?.messages[currentIndex],
              !current.isStreaming, current.role != .assistant || current.isFinished,
              current.litePartRecordIDs == source.litePartRecordIDs,
              let filled = DatabaseBridge.fillHeavyPartPlaceholders(current: current.parts, stored: stored) else { return }
        feeds[sessionID]!.messages[currentIndex].parts = filled
    }

    /// Messages of the chat the panel is showing.
    package var messages: [Message] {
        feeds[visibleKey]?.messages ?? []
    }

    package var hasMoreMessages: Bool {
        get { feeds[visibleKey]?.hasMoreMessages ?? true }
        set {
            objectWillChange.send()
            var feed = feeds[visibleKey] ?? SessionFeed()
            feed.hasMoreMessages = newValue
            feeds[visibleKey] = feed
        }
    }

    package var currentHistoryLimit: Int {
        get { feeds[visibleKey]?.historyLimit ?? MessageHistoryPaginationLogic.initialLimit }
        set {
            objectWillChange.send()
            var feed = feeds[visibleKey] ?? SessionFeed()
            feed.historyLimit = newValue
            feeds[visibleKey] = feed
        }
    }

    /// User messages that live before the loaded window. The chat navigator
    /// adds this offset so its numbering spans the whole session instead of
    /// only the page that happens to be loaded.
    package var olderUserMessageCount: Int {
        feeds[visibleKey]?.olderUserMessageCount ?? 0
    }

    /// Every user message of the visible chat, numbered 1…n. Unlike
    /// `messages`, this list does not shrink when only one history page is
    /// loaded — the navigator can show and jump to the whole session.
    package var navigatorIndex: [UserMessageIndexEntry] {
        feeds[visibleKey]?.navigatorIndex ?? []
    }

    /// True when the loaded window is not the newest tail. The chat must then
    /// page DOWN as well as up (after a navigator jump to old history).
    package var hasNewerMessages: Bool {
        feeds[visibleKey]?.hasNewerMessages ?? false
    }

    /// Global position of the first loaded message, when known.
    package var windowStart: Int? {
        feeds[visibleKey]?.windowStart
    }

    /// Общее число сообщений видимой сессии, когда его можно вычислить из
    /// окна: для хвостового окна это `windowStart + count`. Среднее окно
    /// (`hasNewerMessages`) такого числа не даёт — возвращаем `.max`, чтобы
    /// вызывающие консервативно считали сессию длинной.
    package var visibleTotalMessageCount: Int {
        guard let feed = feeds[visibleKey] else { return 0 }
        if feed.hasNewerMessages { return .max }
        return (feed.windowStart ?? 0) + feed.messages.count
    }

    /// Решение «лента обычным VStack» для показанного чата (ревью
    /// 2026-12-13, A2). Не `@Published`: пишется при первом чтении в body.
    private var eagerStackDecision: (sessionID: String, eager: Bool)?

    /// true — ленту видимого чата строим обычным `VStack`, false — `LazyVStack`.
    ///
    /// Решение принимается один раз, когда у видимого чата появились строки,
    /// по полному числу сообщений в базе (а не по загруженному окну), и не
    /// пересматривается, пока этот чат на экране. Раньше выбор считался от
    /// окна на каждом рендере: 251-е сообщение, страница сервера или срез
    /// хвоста переключали стек посреди стрима или подгрузки, SwiftUI
    /// пересоздавал все строки, а якорь подгрузки уводил ленту.
    package var visibleUsesEagerFeedStack: Bool {
        let key = visibleKey
        if let decision = eagerStackDecision, decision.sessionID == key {
            return decision.eager
        }
        let loaded = visibleTotalMessageCount
        guard loaded > 0 else { return true }
        // The exact local window count, or an unknown middle-window total,
        // already rejects the eager stack. A second COUNT cannot undo that.
        guard ChatScrollLogic.usesEagerFeedStack(totalMessageCount: loaded) else {
            eagerStackDecision = (key, false)
            return false
        }
        // A small database can still have one reply spanning several raw pages.
        // Keep one lazy document for this visit so fetching the missing prefix
        // never replaces a mounted eager stack while the reader is scrolling.
        let persisted = dbBridge.messageCount(sessionId: key)
        let raw = messages
        let fragmented = persisted > raw.count && raw.count == ChatWindowLogic.initialTail
            && raw.lazy.filter { $0.role == .user }.prefix(11).count < 11
        let eager = !fragmented && ChatScrollLogic.usesEagerFeedStack(totalMessageCount: persisted)
        eagerStackDecision = (key, eager)
        return eager
    }

    // MARK: - Mutation

    /// - Input: сообщение.
    /// - Output: нет; сообщение в ленте текущей сессии и в базе.
    /// - What: короткая форма для видимого чата.
    /// - Dependencies: `append(_:to:)`, `currentSessionID`.
    package func append(_ message: Message) {
        append(message, to: currentSessionID)
    }

    /// Append to a specific session. Streaming routes capture their session
    /// before the first await and always write there.
    /// - Input: сообщение и id сессии, захваченный до первого await.
    /// - Output: нет; лента сессии растёт, сообщение сохранено в базе (кроме ленты без
    ///   сессии, о чём пишется в лог).
    /// - What: пустой ленте ставит глобальный индекс первой строки, обновляет индекс
    ///   навигатора для сообщений пользователя и обрезает голову ленты.
    /// - Dependencies: `ChatHistoryWindowLogic`, `UserMessageIndexLogic.appending`,
    ///   `prune(_:)`, `dbBridge.saveMessage`, `refreshStreamingSessions`.
    package func append(_ message: Message, to sessionID: String?) {
        let key = sessionID ?? ""
        // S11: фоновый чат не на экране — его строки не перерисовывают
        // видимую ленту (и не дёргают её прокрутку). Индикаторы в сайдбаре
        // обновляются через `streamingSessionIDs`.
        if key == visibleKey { objectWillChange.send() }
        var feed = feeds[key] ?? SessionFeed()
        // Первая строка пустой ленты получает реальный глобальный индекс:
        // всё, что уже сохранено в БД, лежит выше неё. В новом чате индекс 0,
        // поэтому «Загрузка старых сообщений» над первым сообщением больше не
        // появляется (owner bug 2026-12-05).
        if feed.messages.isEmpty {
            feed.windowStart = ChatHistoryWindowLogic.firstRowIndexAfterAppend(
                storedCountBeforeAppend: dbBridge.messageCount(sessionId: key)
            )
            feed.hasMoreMessages = ChatHistoryWindowLogic.hasOlderMessages(
                windowStart: feed.windowStart,
                fallback: feed.hasMoreMessages
            )
        }
        feed.messages.append(message)
        // Keep the session-wide navigator list in sync without re-querying the
        // database on every streamed chunk.
        if message.role == .user {
            if key == currentSessionID { invalidateOpeningNavigatorSnapshot() }
            feed.navigatorIndex = UserMessageIndexLogic.appending(
                message,
                to: feed.navigatorIndex
            )
        }
        feeds[key] = feed
        prune(key)

        if key.isEmpty {
            AppLog.append("❌ MessageStore.append: currentSessionID is nil, message \(message.id) not saved")
        } else {
            AppLog.append("📝 MessageStore.append: saving message \(message.id) to session \(key)")
            saveHistoryMessage(message, sessionID: key)
        }
        refreshStreamingSessions()
    }

    /// Remove a message from the feed AND from the database.
    ///
    /// Used to roll back a compaction: the summary is only an appended
    /// message, so removing it restores the full model-bound history. The
    /// original turns were never dropped from the feed — only from the
    /// model's view — which is what makes the rollback exact.
    /// - Input: id сообщения, includingUnloaded для отката незагруженной истории.
    /// - Output: true, если удаление подтверждено и строка убрана из ленты.
    /// - What: отменяет его отложенную запись, чтобы она не вернула удалённое.
    /// - Dependencies: `UserMessageIndexLogic.removing`, `streamingWriter.cancel`,
    ///   `dbBridge.deleteMessage`, `refreshStreamingSessions`.
    @discardableResult
    package func remove(id: String, includingUnloaded: Bool = false) -> Bool {
        guard let key = feeds.first(where: { $0.value.messages.contains { $0.id == id } })?.key,
              let index = feeds[key]?.messages.firstIndex(where: { $0.id == id }) else {
            return includingUnloaded && removeUnloadedHistoryRowFencingNavigator(id: id)
        }
        guard key.isEmpty || dbBridge.deleteMessage(id: id) else { return false }
        if key == currentSessionID { invalidateOpeningNavigatorSnapshot() }
        objectWillChange.send()
        // Read-modify-write through a local feed: evaluating the RHS while a
        // mutating subscript access to `feeds` is open is an exclusivity
        // violation (and crashed the test runner).
        if var feed = feeds[key] {
            feed.messages.remove(at: index)
            feed.navigatorIndex = UserMessageIndexLogic.removing(
                id: id,
                from: feed.navigatorIndex
            )
            feeds[key] = feed
        }
        // Не даём отложенной записи воскресить удалённое сообщение.
        streamingWriter.cancel(id: id, sessionID: key)
        if !key.isEmpty {
            updateHistoryFailure(id: id, sessionID: key, failed: false)
        }
        refreshStreamingSessions()
        return true
    }

    /// Reattaches in-memory approval cards after a session switch. Pending
    /// approvals live in `ToolApprovalCenter`, not the database, so a history
    /// reload must merge them back into the matching assistant message.
    /// - Input: карточки ожидающих подтверждений по id ответа ассистента.
    /// - Output: нет; у сообщений видимой ленты обновлены `pendingApprovals`.
    /// - What: правка идёт через локальную копию ленты (иначе нарушение
    ///   эксклюзивного доступа к словарю).
    /// - Dependencies: `feeds`, `visibleKey`.
    package func setPendingApprovals(_ approvalsByAssistant: [String: [PendingToolApproval]]) {
        guard !messages.isEmpty else { return }
        objectWillChange.send()
        // Mutate a local copy: assigning into `feeds[...]` while the RHS reads
        // the same dictionary is an exclusivity violation.
        guard var feed = feeds[visibleKey] else { return }
        for index in feed.messages.indices {
            feed.messages[index].pendingApprovals =
                approvalsByAssistant[feed.messages[index].id] ?? []
        }
        feeds[visibleKey] = feed
    }

    /// - Input: id сообщения.
    /// - Output: нет; сообщение помечено законченным и не стримящимся.
    /// - What: финал ответа модели.
    /// - Dependencies: `update(id:mutate:)`.
    package func setFinished(id: String) {
        update(id: id) { msg in
            msg.isFinished = true
            msg.setStreaming(false)
        }
    }

    /// Drop every loaded conversation. Used by tests and by a full reset; the
    /// panel itself calls `detach()` when no chat is selected so background
    /// turns keep their feeds.
    /// - Input: нет.
    /// - Output: нет; все ленты и выбор сессии сброшены.
    /// - What: сначала дописывает отложенные записи в базу.
    /// - Dependencies: `streamingWriter.flushAll`.
    package func clear() {
        streamingWriter.flushAll()
        objectWillChange.send()
        feeds.removeAll()
        unsavedHistoryIDs.removeAll()
        currentSessionID = nil
        loadingSessionID = nil
        loadedSessionID = nil
        streamingSessionIDs = []
    }

    /// Stop showing a chat without discarding any feed. A turn that is still
    /// streaming into one of those feeds keeps running.
    /// - Input: нет.
    /// - Output: нет; панель не показывает чат, ленты остаются в памяти.
    /// - What: идущий в фоне ответ продолжает писать в свою ленту.
    /// - Dependencies: `streamingWriter.flushAll`.
    package func detach() {
        streamingWriter.flushAll()
        currentSessionID = nil
        loadingSessionID = nil
        loadedSessionID = nil
    }

    /// - Input: нет.
    /// - Output: нет; `streamingSessionIDs` равен множеству сессий с идущим стримом.
    /// - What: учитывает и стримы, отложенные прыжком навигатора; публикует только
    ///   при изменении.
    /// - Dependencies: `feeds`.
    package func refreshStreamingSessions() {
        var ids: Set<String> = []
        for (key, feed) in feeds where !key.isEmpty {
            // Detached-стримы (F-R7-2) тоже держат сессию «живой»:
            // иначе подтверждение выхода/стоп считали бы чат пустым.
            if feed.messages.contains(where: { $0.isStreaming })
                || feed.detachedStreaming.contains(where: { $0.isStreaming }) {
                ids.insert(key)
            }
        }
        if ids != streamingSessionIDs {
            streamingSessionIDs = ids
        }
    }

    // MARK: - Markdown pre-rendering

    /// Pre-build the attributed markdown for large messages in the background
    /// right after history loads. The first scroll into a big message then
    /// finds a ready layout instead of stalling the main thread (user report
    /// 2026-11-01: thumb spins at the message boundary).
    ///
    /// The chat splits a message at fenced code blocks and inline images and
    /// gives only the prose segments to the selectable markdown renderer;
    /// code blocks and images have their own views. Prewarming the raw message
    /// text would therefore build entries no row ever asks for, so the same
    /// split is applied here.
    /// - Input: сообщения для прогрева (по умолчанию — видимая лента).
    /// - Output: нет; запущена фоновая задача прогрева, предыдущая отменена.
    /// - What: греет только прозу последних восьми законченных сообщений, затем
    ///   строки рендера.
    /// - Dependencies: `MarkdownMediaSegmentLogic.parallelPrewarmProseTexts`,
    ///   `MarkdownAttributedStringBuilder.prewarm`, `scheduleRenderedPrewarm`.
    package func scheduleMarkdownPrewarm(for messages: [Message]? = nil) {
        // Полная история больше не режется пагинатором, поэтому prewarm
        // греет только видимый хвост (чат открывается у низа): остальные
        // строки строятся лениво при первом появлении, а спойлеры не
        // рендерятся и не грузятся до раскрытия (owner 2026-12-12).
        let allLoaded = messages ?? self.messages
        let source = Array(allLoaded.suffix(8))
        let sourceTexts = source.filter { !$0.isStreaming }.map(\.content)

        let fontSize = markdownPrewarmFontSize
        let textColor = markdownPrewarmTextColor
        let root = markdownPrewarmProjectRoot
        let settings = markdownPrewarmCodeSettings
        let isLight = markdownPrewarmIsLightInterface

        markdownPrewarmTask?.cancel()
        markdownPrewarmTask = nil
        if !sourceTexts.isEmpty {
            markdownPrewarmTask = Task.detached(priority: .utility) {
                guard let proseTexts = await MarkdownMediaSegmentLogic.parallelPrewarmProseTexts(from: sourceTexts),
                      !proseTexts.isEmpty, !Task.isCancelled else { return }
                MarkdownAttributedStringBuilder.prewarm(
                    texts: proseTexts,
                    fontSize: fontSize,
                    textColor: textColor,
                    projectRoot: MessageStore.markdownCacheRoot(root),
                    codeSettings: settings,
                    isLightInterface: isLight
                )
            }
        }

        scheduleRenderedPrewarm(messages: allLoaded, projectRoot: root)
    }

    // MARK: - Durable history status

    private var unsavedHistoryIDs: [String: Set<String>] = [:]

    package var hasUnsavedHistoryChanges: Bool {
        unsavedHistoryIDs[visibleKey]?.isEmpty == false
    }

    /// - Input: the owning chat, not necessarily the currently visible one.
    /// - Output: IDs whose most recent history write was not acknowledged.
    /// - What: lets the local reload distinguish an old SQLite copy from a retained unsaved row.
    /// - Dependencies: `unsavedHistoryIDs`.
    func unacknowledgedHistoryIDs(sessionID: String) -> Set<String> {
        unsavedHistoryIDs[sessionID] ?? []
    }

    /// - Input: снимок сообщения и его чат.
    /// - Output: состояние видимого предупреждения зависит от исхода записи.
    /// - What: сохраняет один раз; не повторяет запрос модели или транзакцию.
    /// - Dependencies: `MessagePersistenceReporting`.
    private func saveHistoryMessage(_ message: Message, sessionID: String) {
        let bridge = dbBridge
        guard let reporting = bridge as? any MessagePersistenceReporting else {
            bridge.saveMessage(message, sessionId: sessionID)
            return
        }
        let saved = reporting.saveMessageReportingFailure(message, sessionId: sessionID)
        updateHistoryFailure(id: message.id, sessionID: sessionID, failed: !saved)
    }

    /// - Input: id сообщения и чата, признак последнего отказа.
    /// - Output: обновляет только этот id, без перерисовки других чатов.
    /// - What: успешная запись одного сообщения не скрывает сбой другого.
    /// - Dependencies: `unsavedHistoryIDs`.
    private func updateHistoryFailure(id: String, sessionID: String, failed: Bool) {
        guard (unsavedHistoryIDs[sessionID]?.contains(id) == true) != failed else { return }
        if sessionID == visibleKey { objectWillChange.send() }
        if failed { unsavedHistoryIDs[sessionID, default: []].insert(id) }
        else { unsavedHistoryIDs[sessionID]?.remove(id) }
        if unsavedHistoryIDs[sessionID]?.isEmpty == true { unsavedHistoryIDs.removeValue(forKey: sessionID) }
    }
}
