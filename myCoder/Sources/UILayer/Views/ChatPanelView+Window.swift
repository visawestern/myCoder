import SwiftUI
import AppKit

/// W1 (owner 2026-12-12): лента — окно сообщений, а не вся сессия в памяти.
/// Чат открывается хвостом, старые страницы подгружаются заранее при
/// прокрутке вверх, вставка сверху не двигает видимые строки, а при возврате
/// к низу голова ленты снова срезается (`MessageStore.prune`).
extension ChatPanelView {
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

    /// Подключить ленту к якорю вставки сверху.
    ///
    /// - Input: нет.
    /// - Output: нет — store взводит якорь моста перед каждой вставкой
    ///   старой страницы.
    /// - What: якорь взводится в том же проходе главного потока, что и
    ///   мутация ленты, поэтому компенсация попадает в первую же раскладку.
    /// - Dependencies: `MessageStore.onWillPrependOlder`, `ChatScrollBridge`.
    package func installWindowHooks() {
        messageStore.onWillPrependOlder = {
            // Exact known ordinary mapping first, preserving stock height/row
            // compensation. An unknown mapping retains the old fallback.
            if passiveOrdinaryPrepend.armWillPrepend(rowFrames: chatRowFrames) { return }
            chatScrollBridge.armPrependAnchor(rowFrames: chatRowFrames)
        }
    }

    /// Снять хук якоря при уходе панели.
    ///
    /// - Input: нет.
    /// - Output: нет.
    /// - What: store переживает панель; висящий хук держал бы её захват.
    /// - Dependencies: `MessageStore.onWillPrependOlder`.
    package func removeWindowHooks() {
        messageStore.onWillPrependOlder = nil
    }

    /// Проверить на тике скролла, не пора ли подгрузить старую страницу.
    ///
    /// - Input: снимок скролла.
    /// - Output: нет.
    /// - What: грузит, когда читатель ушёл от низа и до верха меньше
    ///   полутора экранов — страница встаёт до того, как верх покажется.
    /// - Dependencies: `ChatWindowLogic.shouldLoadOlder`, `loadOlderPage`.
    package func maybeLoadOlderPage(snapshot: ChatScrollBridge.Snapshot) {
        // An unacknowledged explicit focus owns its layout transition, not
        // an implicit page at an estimated intermediate offset. Actual
        // local input retires this exact request; explicit seek is separate.
        guard !hasPendingFocusInCurrentChat else { return }
        guard ChatWindowLogic.shouldLoadOlder(
            offsetY: snapshot.offsetY,
            viewportHeight: snapshot.viewportHeight,
            hasMore: messageStore.hasMoreMessages || hasStructuralResidentOlderRows,
            isLoading: messageStore.isLoadingOlder || messageStore.isPagingOlder || passiveLazyPrepend.hasPendingPage,
            isFollowing: isChatBottomVisible
        ) else { return }
        // An eligible exact latest-ten gap is requested by this scene's
        // genuine wheel/settled input, not a shared/layout-only snapshot.
        // Geometry-only notifications, including our own prepend, must not
        // start an inline read. The local wheel / user-settle path owns it.
        if passiveLazyStructural.window?.hasHiddenCanonicalRows == true { return }
        guard !shouldDeferOrdinaryLatestTenAutomaticPaging else { return }
        loadOlderPage()
    }

    /// Подгрузка по колесу, когда короткой ленте некуда крутиться.
    ///
    /// - Input: событие колеса.
    /// - Output: нет.
    /// - What: offset не меняется — снимка скролла нет; жест вверх над
    ///   лентой у самого верха сам служит сигналом.
    /// - Dependencies: `ChatWindowLogic.shouldLoadOlderOnWheel`.
    package func loadOlderOnWheelIfNeeded(_ event: NSEvent) {
        if requestOrdinaryLatestTenPage(event: event) { return }
        let bridge = chatScrollBridge
        guard bridge.isEventOverChat(event) else { return }
        if passiveLazyStructural.window != nil {
            scheduleResidentSettle(towardOlder: PassiveResidentOlderIntent.wheelIntent(deltaY: event.scrollingDeltaY))
            return
        }
        let snapshot = bridge.currentSnapshot()
        guard ChatWindowLogic.shouldLoadOlderOnWheel(
            deltaY: event.scrollingDeltaY,
            offsetY: snapshot.offsetY,
            viewportHeight: snapshot.viewportHeight,
            hasMore: messageStore.hasMoreMessages || hasStructuralResidentOlderRows,
            isLoading: messageStore.isLoadingOlder || messageStore.isPagingOlder || passiveLazyPrepend.hasPendingPage
        ) else { return }
        loadOlderPage()
    }

    /// Подгрузить одну старую страницу.
    ///
    /// - Input: нет (видимый чат).
    /// - Output: нет.
    /// - What: локальная лента читает и готовит страницу в фоне (P1:
    ///   база, декодирование, разбор markdown — не на главном потоке); лента
    ///   с сервера просит у сервера хвост длиннее и, если он ничего не дал,
    ///   добирает из базы. Видимые строки держит якорь моста.
    /// - Dependencies: `MessageStore.loadOlderFromDatabaseInBackground`,
    ///   `loadHistory`.
    package func loadOlderPage() {
        guard ordinaryLatestTenPending == nil, !inlineHistoryOwnsPaging else { return }
        if revealStructuralOlderRows() { return }
        guard let sessionID = messageStore.currentSessionID,
              !messageStore.messages.isEmpty,
              !messageStore.isPagingOlder else { return }
        if messageStore.visibleWindowStart != nil || !appState.serverConnected {
            Task { @MainActor in
                let geometryRequest = passiveOrdinaryPrepend.beginPage()
                let lazyRequest = passiveLazyPrepend.beginPage()
                let applied = await messageStore.loadOlderFromDatabaseInBackground(
                    sessionId: sessionID, pageSize: ChatWindowLogic.pageSize,
                    beforeVisiblePrepend: {
                        guard let lazyRequest else { return false }
                        // This exact direct page can have been revoked by real
                        // reader input while its existing database read ran.
                        return passiveLazyPrepend.armWillPrepend(requestID: lazyRequest)
                    })
                passiveOrdinaryPrepend.finishPage(requestID: geometryRequest, applied: applied)
                passiveLazyPrepend.finishPage(requestID: lazyRequest, applied: applied)
            }
            return
        }
        let countBefore = messageStore.messages.count
        Task { @MainActor in
            _ = await messageStore.loadHistory(
                sessionID: sessionID,
                client: appState.mimoClient,
                useServer: true)
            guard messageStore.currentSessionID == sessionID,
                  messageStore.messages.count == countBefore else { return }
            await messageStore.loadOlderFromDatabaseInBackground(
                sessionId: sessionID, pageSize: ChatWindowLogic.pageSize)
        }
    }

    /// Догрузить ленту до нужного сообщения (навигатор, фокус).
    ///
    /// - Input: id сессии и сообщения.
    /// - Output: true, если сообщение теперь в ленте.
    /// - What: сначала крупные страницы из локальной базы, затем — для
    ///   истории только на сервере — страницы сервера. Лишние строки
    ///   срежутся, когда чат вернётся к низу.
    /// - Dependencies: `MessageStore.loadOlderUntilContains`, `loadHistory`.
    @MainActor
    package func seekMessage(_ messageID: String, sessionID: String, mayApply: @escaping @MainActor () -> Bool) async -> Bool {
        let canContinue: @MainActor () -> Bool = {
            !Task.isCancelled && mayApply() && messageStore.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true
        }
        guard canContinue() else { return false }
        exposeStructuralRowsForCanonicalSeek()
        if messageStore.loadOlderUntilContains(sessionId: sessionID, messageID: messageID, mayApply: canContinue) {
            return true
        }
        guard canContinue(), appState.serverConnected else { return false }
        var pages = 0
        while !messageStore.messages.contains(where: { $0.id.utf8.elementsEqual(messageID.utf8) }) {
            guard canContinue(), messageStore.hasMoreMessages,
                  pages < ChatWindowLogic.seekPageLimit else { return false }
            pages += 1
            let loaded = await messageStore.loadHistory(sessionID: sessionID, client: appState.mimoClient,
                                                        mayApply: canContinue)
            if !loaded { return false }
        }
        return canContinue()
    }
}
