import AppKit
import Combine
import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// W1/S1/S2 (owner 2026-12-12): лента — окно сообщений «как в Telegram»,
/// вставка старой страницы сверху не двигает видимые строки, стрим не
/// перерисовывает чат чаще кадра.
@MainActor
@Suite("Окно ленты чата и стрим без тормозов")
struct ChatWindowTests {

    /// Локальная база из `total` сообщений m0…m(total-1).
    private final class PagedBridge: MessageHistoryBridging {
        let all: [Message]
        private let takes = Mutex<[Int?]>([])
        /// Какие хвосты просили у базы: nil — полная загрузка чата.
        var requestedTakes: [Int?] { takes.withLock { $0 } }
        init(total: Int) {
            all = (0..<total).map { Message(id: "m\($0)", role: .user, content: "m\($0)") }
        }
        func loadMessageTail(sessionId: String, take: Int?) -> [Message] {
            takes.withLock { $0.append(take) }
            return take.map { Array(all.suffix($0)) } ?? all
        }
        func messageCount(sessionId: String) -> Int { all.count }
        func userMessageCountBefore(sessionId: String, index: Int) -> Int { index }
        func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] { [] }
        func loadOlderPage(sessionId: String, beforeIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) {
            let start = max(0, beforeIndex - pageSize)
            return (Array(all[start..<beforeIndex]), start > 0)
        }
        func loadNewerPage(sessionId: String, afterIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { ([], false) }
        func loadMessageWindow(sessionId: String, messageID: String, before: Int, after: Int) -> MessageWindow? { nil }
        func saveMessage(_ message: Message, sessionId: String) {}
        func deleteMessage(id: String) -> Bool { true }
    }

    @Test("Подгрузка вверх: только вне следования и у верха")
    func loadOlderRule() {
        #expect(ChatWindowLogic.shouldLoadOlder(offsetY: 100, viewportHeight: 600,
                                                hasMore: true, isLoading: false, isFollowing: false))
        #expect(!ChatWindowLogic.shouldLoadOlder(offsetY: 100, viewportHeight: 600,
                                                 hasMore: true, isLoading: false, isFollowing: true))
        #expect(!ChatWindowLogic.shouldLoadOlder(offsetY: 2000, viewportHeight: 600,
                                                 hasMore: true, isLoading: false, isFollowing: false))
        #expect(!ChatWindowLogic.shouldLoadOlder(offsetY: 0, viewportHeight: 600,
                                                 hasMore: false, isLoading: false, isFollowing: false))
        #expect(!ChatWindowLogic.shouldLoadOlder(offsetY: 0, viewportHeight: 600,
                                                 hasMore: true, isLoading: true, isFollowing: false))
        // Колесо: короткая лента не скроллится, жест вверх сам просит страницу.
        #expect(ChatWindowLogic.shouldLoadOlderOnWheel(deltaY: 3, offsetY: 0, viewportHeight: 600,
                                                       hasMore: true, isLoading: false))
        #expect(!ChatWindowLogic.shouldLoadOlderOnWheel(deltaY: -3, offsetY: 0, viewportHeight: 600,
                                                        hasMore: true, isLoading: false))
    }

    @Test("Якорь вставки сверху сдвигает offset ровно на прирост высоты")
    func prependAnchorCompensation() {
        let anchor = ChatPrependAnchor(documentHeight: 1000, expiresAt: Date().addingTimeInterval(1))
        #expect(anchor.compensatedOffset(newDocumentHeight: 1400, currentOffsetY: 50) == 450)
        #expect(anchor.compensatedOffset(newDocumentHeight: 1000.2, currentOffsetY: 50) == nil)
    }

    @Test("Мост компенсирует вставку синхронно на смене кадра документа")
    func bridgeCompensatesPrepend() {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let document = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 300, height: 1000))
        scroll.documentView = document
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.attach(from: document)
        defer { bridge.prependAnchor = nil; bridge.detach() }

        bridge.armPrependAnchor()
        #expect(bridge.prependAnchor != nil)
        // Наблюдатель кадра документа применяет компенсацию синхронно.
        document.setFrameSize(NSSize(width: 300, height: 1300))
        _ = bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification)
        #expect(abs(scroll.contentView.bounds.origin.y - 400) < 0.5,
                "видимые строки остались на месте: offset сдвинут на прирост 300")
        // Истёкший якорь ничего не трогает и снимается.
        bridge.prependAnchor = ChatPrependAnchor(documentHeight: 1300, expiresAt: Date().addingTimeInterval(-1))
        #expect(!bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification))
        #expect(bridge.prependAnchor == nil)
    }

    @Test("Якорь по видимой строке (как Telegram saveVisible) добивает остаток")
    func rowAnchorKeepsVisibleRow() {
        let now = Date()
        let frames: [String: CGRect] = [
            "above": CGRect(x: 0, y: 0, width: 100, height: 80),
            "top": CGRect(x: 0, y: 90, width: 100, height: 80),
            "next": CGRect(x: 0, y: 200, width: 100, height: 80)
        ]
        let anchor = ChatPrependRowAnchor.topVisible(
            frames: frames, offsetY: 100, viewportHeight: 300, now: now)
        #expect(anchor?.id == "top")
        #expect(anchor?.viewportY == -10)
        // Вставили 400 сверху и хвост вырос на 20: компенсация по высоте
        // дала offset 520, строка теперь на 490 — ставим offset 500.
        #expect(anchor?.correctedOffset(rowMinY: 490, currentOffsetY: 520) == 500)
        #expect(anchor?.correctedOffset(rowMinY: 490, currentOffsetY: 500.5) == nil)
        #expect(ChatPrependRowAnchor.topVisible(frames: [:], offsetY: 0, viewportHeight: 300) == nil)
    }

    private final class FlippedDocument: NSView {
        override var isFlipped: Bool { true }
    }

    @Test("Открытие хвостом, страница вверх, срез при возврате к низу")
    func windowLifecycle() {
        let bridge = PagedBridge(total: 500)
        let store = MessageStore(maxVisible: 100, pruneBuffer: 30, bridge: bridge)
        var prepends = 0
        store.onWillPrependOlder = { prepends += 1 }
        store.loadFromDatabase(sessionId: "s1", limit: ChatWindowLogic.initialTail)
        #expect(store.messages.count == ChatWindowLogic.initialTail)
        #expect(store.hasMoreMessages)

        store.isPinnedToBottom = false
        for _ in 0..<3 {
            _ = store.loadOlderFromDatabase(sessionId: "s1", pageSize: ChatWindowLogic.pageSize)
        }
        #expect(prepends == 3, "каждая вставка сверху взводит якорь")
        #expect(store.messages.count == 180, "пока читают историю, ничего не срезается")
        #expect(store.messages.first?.id == "m320")

        store.isPinnedToBottom = true
        #expect(store.messages.count == 100, "у низа окно снова 100 строк")
        #expect(store.messages.last?.id == "m499")
        #expect(store.windowStart == 400)
        #expect(store.hasMoreMessages)
    }

    /// - Input: фоновая подгрузка страницы.
    /// - Output: вставка как у синхронной, якорь взведён, флаг снят.
    /// - What: проверяет P1 на поддельной базе.
    /// - Dependencies: `MessageStore`, `PagedBridge`.
    @Test("Страница вверх готовится в фоне и встаёт так же, как синхронная")
    func backgroundPageMatchesSync() async {
        let bridge = PagedBridge(total: 500)
        let store = MessageStore(maxVisible: 100, pruneBuffer: 30, bridge: bridge)
        var prepends = 0
        store.onWillPrependOlder = { prepends += 1 }
        store.loadFromDatabase(sessionId: "s1", limit: ChatWindowLogic.initialTail)
        store.isPinnedToBottom = false
        let firstBefore = store.messages.first?.id

        let added = await store.loadOlderFromDatabaseInBackground(
            sessionId: "s1", pageSize: ChatWindowLogic.pageSize)
        #expect(added)
        #expect(prepends == 1, "якорь взводится в проходе вставки")
        #expect(store.messages.count == ChatWindowLogic.initialTail + ChatWindowLogic.pageSize)
        #expect(store.messages.dropFirst(ChatWindowLogic.pageSize).first?.id == firstBefore)
        #expect(store.windowStart == 500 - ChatWindowLogic.initialTail - ChatWindowLogic.pageSize)
        #expect(!store.isPagingOlder, "флаг снят после вставки")
    }

    /// - Input: страница 20…29 при показанной m29.
    /// - Output: 9 новых строк, счёт вопросов, данные рендера.
    /// - What: проверяет `prepareOlderPage` без главного потока.
    /// - Dependencies: `MessageStore.prepareOlderPage`.
    @Test("Фоновая подготовка: без дублей, со счётом вопросов и данными рендера")
    func prepareOlderPageInBackground() {
        let bridge = PagedBridge(total: 50)
        let page = MessageStore.prepareOlderPage(
            bridge: bridge,
            sessionId: "s1",
            knownStart: 30,
            loadedCount: 20,
            existingIDs: ["m29"],
            pageSize: 10,
            profile: OlderPageRenderProfile(
                fontSize: 14, textColor: .primary, projectRoot: nil,
                codeSettings: .default, isLightInterface: true)
        )
        #expect(page.start == 30)
        #expect(page.fresh.map(\.id) == (20..<29).map { "m\($0)" }, "уже показанная строка не дублируется")
        #expect(page.olderUserMessageCount == 21)
        #expect(page.hasMore)
        #expect(page.renderedRows.count == page.fresh.count)
        #expect(page.renderedRows["m20"]?.contentHash
            == RenderedPairBuilder.contentHash(message: page.fresh[0], projectRoot: ""))
    }

    /// - Input: сообщение и корень проекта.
    /// - Output: хэши сборки и поиска равны.
    /// - What: кэш рендера строки снова попадает.
    /// - Dependencies: `RenderedPairBuilder`, исходник `MessageRow`.
    @Test("Хэш строки совпадает с хэшем сохранённого рендера (кэш попадает)")
    func renderedRowHashMatchesLookup() throws {
        let message = Message(id: "x", role: .assistant, content: "**hi**")
        let built = RenderedPairBuilder.buildRow(message: message, projectRoot: "/p")
        #expect(built.contentHash == RenderedPairBuilder.contentHash(message: message, projectRoot: "/p"))
        let row = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/MessageRowView.swift")
        #expect(row.contains("RenderedPairBuilder.contentHash(message: message, projectRoot: projectRoot)"))
        #expect(!row.contains("contentHash: RenderedPairBuilder.contentHash(message: message)\n"))
    }

    @Test("Корень кэша markdown при прогреве совпадает с корнем строки ленты")
    func markdownCacheRootMatchesRow() {
        #expect(MessageStore.markdownCacheRoot(nil) == nil)
        #expect(MessageStore.markdownCacheRoot("") == nil)
        #expect(MessageStore.markdownCacheRoot("/p") == "/p")
    }

    /// - Input: сообщения окна (включая стримящее) и корень проекта.
    /// - Output: строки только нестримящих, по id, с совпадающим хэшем.
    /// - What: параллельная подготовка рендера при открытии чата строит
    ///   данные вне главного потока и сеет кэш (S1f).
    /// - Dependencies: `MessageStore.prewarmRenderedRows`.
    @Test("Параллельный преварм строит строки нестримящих сообщений (S1f)")
    func prewarmRenderedRowsSkipsStreaming() {
        let done = Message(id: "p1", role: .assistant, content: "**готово**", isFinished: true)
        let streaming = Message(id: "p2", role: .assistant, content: "ещё идёт", isStreaming: true)
        let rows = MessageStore.prewarmRenderedRows(
            messages: [done, streaming], projectRoot: "/p")
        #expect(Set(rows.keys) == ["p1"])
        #expect(rows["p1"]?.contentHash
            == RenderedPairBuilder.contentHash(message: done, projectRoot: "/p"))
        #expect(rows["p1"]?.displayTexts == ["**готово**"])
    }

    @Test("Переход к старому сообщению догружает страницы до цели")
    func seekPagesToTarget() {
        let bridge = PagedBridge(total: 2000)
        let store = MessageStore(bridge: bridge)
        store.loadFromDatabase(sessionId: "s1", limit: ChatWindowLogic.initialTail)
        #expect(store.loadOlderUntilContains(sessionId: "s1", messageID: "m5"))
        #expect(store.messages.contains { $0.id == "m5" })
        #expect(!store.loadOlderUntilContains(sessionId: "s1", messageID: "missing"))
    }

    @Test("Стримящая строка в голове ленты не срезается")
    func pruneKeepsStreamingHead() {
        let store = MessageStore(maxVisible: 2, pruneBuffer: 0, bridge: PagedBridge(total: 0))
        store.append(Message(id: "s", role: .assistant, content: "", isStreaming: true, isFinished: false), to: "bg")
        for i in 0..<4 {
            store.append(Message(id: "u\(i)", role: .user, content: "q"), to: "bg")
        }
        #expect(store.messages(in: "bg").first?.id == "s")
    }

    /// - Input: стрим в фоновом чате при открытом другом.
    /// - Output: ни одной публикации видимой панели.
    /// - What: S11 — генерация в одном чате не перерисовывает и не
    ///   прокручивает другой.
    /// - Dependencies: `MessageStore`, `PagedBridge`.
    @Test("Стрим фонового чата не публикует изменения видимой панели (S11)")
    func backgroundStreamDoesNotPublish() {
        let store = MessageStore(bridge: PagedBridge(total: 0))
        store.append(Message(id: "b", role: .assistant, content: "", isStreaming: true, isFinished: false), to: "bg")
        store.currentSessionID = "s1"
        var count = 0
        let cancellable = store.objectWillChange.sink { count += 1 }
        defer { cancellable.cancel() }
        for i in 0..<5 {
            store.update(id: "b") { $0.content += "\(i)" }
        }
        store.append(Message(id: "b2", role: .assistant, content: "x"), to: "bg")
        #expect(count == 0)
        #expect(store.messages(in: "bg").first?.content == "01234")
    }

    @Test("Дельты стрима публикуются не чаще кадра; финал — тоже доходит")
    func streamingPublishIsCoalesced() async {
        let store = MessageStore(bridge: PagedBridge(total: 0))
        store.currentSessionID = "s1"
        store.append(Message(id: "a", role: .assistant, content: "", isStreaming: true, isFinished: false), to: "s1")
        var count = 0
        let cancellable = store.objectWillChange.sink { count += 1 }
        defer { cancellable.cancel() }
        for i in 0..<20 {
            store.update(id: "a") { $0.content += "\(i)" }
        }
        #expect(count == 1, "20 дельт подряд — одна публикация сразу")
        try? await Task.sleep(nanoseconds: 120_000_000)
        #expect(count == 2, "и одна отложенная на следующий кадр")
        #expect(store.messages.last?.content.hasSuffix("19") == true)
    }

    @Test("Поиск строки для дельты: видимая лента, с конца")
    func locateVisibleFirst() {
        let store = MessageStore(bridge: PagedBridge(total: 0))
        store.append(Message(id: "x", role: .user, content: "bg"), to: "bg")
        store.currentSessionID = "s1"
        store.append(Message(id: "x", role: .user, content: "vis"), to: "s1")
        #expect(store.locateFeedMessage(id: "x")?.0 == "s1")
        #expect(store.locateFeedMessage(id: "none") == nil)
    }

    @Test("При открытии большого чата запрашивается ровно одна страница")
    func initialTailOnly() throws {
        let bridge = PagedBridge(total: ChatWindowLogic.initialTail + 19)
        let history = try #require(CachedOpeningHistory.read(for: "s1", bridge: bridge))
        #expect(bridge.requestedTakes == [ChatWindowLogic.initialTail])
        #expect(history.start == 19)
        #expect(history.messages.first?.id == "m19")
        #expect(history.messages.count == ChatWindowLogic.initialTail)
    }

    @Test("Чат открывается хвостом, навигатор и фокус ищут цель страницами")
    func wiringUsesWindow() throws {
        let history = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+OpenHistory.swift")
        #expect(history.contains("client.getMessages(sessionID: sessionID, limit: ChatWindowLogic.initialTail)"))
        #expect(history.contains("loadFromDatabase(sessionId: sessionID, limit: ChatWindowLogic.initialTail)"))
        #expect(!history.contains("limit: nil"))
        let paging = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Paging.swift")
        #expect(paging.contains("await seekMessage(messageID, sessionID: sessionID)"))
        let scroll = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        #expect(scroll.contains("maybeLoadOlderPage(snapshot: snapshot)"))
        #expect(scroll.contains("loadOlderOnWheelIfNeeded(event)"))
        #expect(!scroll.contains("loadFromDatabase(sessionId: sessionID, limit: nil)"))
    }

    /// - Input: короткий и длинный чат из поддельной базы.
    /// - Output: выбор стека не меняется, пока чат на экране.
    /// - What: A2 (ревью 2026-12-13) — 251-е сообщение или страница не
    ///   переключают VStack/LazyVStack посреди стрима.
    /// - Dependencies: `MessageStore.visibleUsesEagerFeedStack`, `PagedBridge`.
    @Test("Стек ленты решается один раз на показ чата (A2)")
    func feedStackDecisionIsFrozen() {
        let short = MessageStore(maxVisible: 400, pruneBuffer: 30, bridge: PagedBridge(total: 240))
        short.loadFromDatabase(sessionId: "s1", limit: ChatWindowLogic.initialTail)
        #expect(short.visibleUsesEagerFeedStack)
        for index in 0..<30 {
            short.append(Message(id: "n\(index)", role: .assistant, content: "n"))
        }
        #expect(short.visibleTotalMessageCount > ChatScrollLogic.eagerFeedLimit)
        #expect(short.visibleUsesEagerFeedStack, "рост ленты не переключает стек")

        let long = MessageStore(maxVisible: 100, pruneBuffer: 30, bridge: PagedBridge(total: 500))
        long.loadFromDatabase(sessionId: "s1", limit: ChatWindowLogic.initialTail)
        #expect(!long.visibleUsesEagerFeedStack, "длинный чат — ленивый стек по числу в базе")
    }

    /// Owner 2026-12-13: «чатик из базы открывается за 20 секунд». Открытие
    /// большого чата читает из базы только последнее окно, а не весь чат.
    @Test("Открытие чата из базы просит только последнее окно")
    func openingReadsOnlyTheLastWindow() {
        let bridge = PagedBridge(total: 5_000)
        let store = MessageStore(maxVisible: 100, pruneBuffer: 30, bridge: bridge)
        store.loadFromDatabase(sessionId: "s1", limit: ChatWindowLogic.initialTail)
        #expect(bridge.requestedTakes == [ChatWindowLogic.initialTail])
        #expect(store.messages.count == ChatWindowLogic.initialTail)
        #expect(store.messages.last?.id == "m4999")
        #expect(store.hasMoreMessages)
    }

    /// Сервер, который не уважает limit, не должен заливать в ленту весь чат.
    @Test("Страница сервера при открытии обрезается до окна")
    func serverOpeningPageIsCapped() {
        let many = Array(0..<3_000)
        #expect(ChatWindowLogic.openingTail(many) == Array(2_940..<3_000))
        #expect(ChatWindowLogic.openingTail([1, 2]) == [1, 2])
    }

    /// Строка чата в сайдбаре не строит выгрузку всего чата при отрисовке.
    @Test("Меню строки чата не читает весь чат при отрисовке")
    func sidebarRowDoesNotBuildTranscript() throws {
        let rows = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/SidebarChatRows.swift")
        #expect(!rows.contains("ShareLink(item: appState.sessionTranscriptMarkdown"))
        #expect(rows.contains("shareSessionTranscript(sessionId:"))
    }
}
