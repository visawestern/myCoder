import Foundation

extension AppState {
    /// Добавляет (или обновляет) вкладку для открытого чата.
    ///
    /// - Input: чат, который стал текущим.
    /// - Output: none; список вкладок сохраняется в UserDefaults.
    /// - What: вызывается при каждой смене выбранного чата; суб-агентские
    ///   чаты вкладок не получают (они живут в правой панели).
    /// - Dependencies: `ChatTabStripLogic`.
    @MainActor
    package func registerChatTab(for session: ChatSession) {
        guard session.parentSessionID == nil else { return }
        let existing = openChatTabs.first { $0.id == session.id }
        let tab = ChatTab(id: session.id, title: session.title,
                          directory: session.directory,
                          isPinned: existing?.isPinned ?? false)
        let updated = ChatTabStripLogic.open(openChatTabs, tab)
        guard updated != openChatTabs else { return }
        openChatTabs = updated
        persistChatTabs()
    }

    /// Живой чат для вкладки, если он уже загружен в память.
    @MainActor
    /// - Input: `id` — String
    /// - Output: ChatSession?
    /// - What: Живой чат для вкладки, если он уже загружен в память.
    /// - Dependencies: `ChatSession`
    package func liveSession(forChatTab id: String) -> ChatSession? {
        if let session = sessions.first(where: { $0.id == id }) { return session }
        for list in sidebarProjectSessions.values {
            if let session = list.first(where: { $0.id == id }) { return session }
        }
        return sidebarProjectlessSessions.first { $0.id == id }
    }

    /// Открывает чат вкладки, при необходимости переключая проект.
    ///
    /// - Input: id вкладки.
    /// - Output: none.
    /// - What: чат, удалённый в другом месте, закрывает свою вкладку вместо
    ///   того, чтобы открыть пустой экран.
    /// - Dependencies: `selectSession`, the window's `databaseBridge`.
    @MainActor
    package func selectChatTab(id: String) {
        guard let tab = openChatTabs.first(where: { $0.id == id }) else { return }
        if let live = liveSession(forChatTab: id) {
            selectSession(live)
            return
        }
        guard let exists = databaseBridge.sessionExistence(id: id) else {
            shellActionNotice = L.t("Chat storage is unavailable. Try again later.")
            shellActionNoticeTone = .warning
            return
        }
        guard exists else {
            closeChatTab(id: id)
            shellActionNotice = "This chat no longer exists — its tab was closed."
            shellActionNoticeTone = .error
            return
        }
        selectSession(ChatSession(id: tab.id, title: tab.title, directory: tab.directory))
    }

    /// Закрывает вкладку; если она была текущей — открывает соседнюю,
    /// а без соседей возвращает стартовый экран текущего проекта.
    ///
    /// Закрытая вкладка попадает в стек «недавно закрытых» — меню вкладки
    /// может вернуть её (как ⇧⌘T в браузере).
    @MainActor
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Закрывает вкладку; если она была текущей — открывает соседнюю, а без соседей возвращает стартовый экран текущего проекта.
    /// - Dependencies: `ChatTabStripLogic.close`
    package func closeChatTab(id: String) {
        let wasSelected = selectedSession?.id == id
        if let tab = openChatTabs.first(where: { $0.id == id }) {
            pushRecentlyClosed(tab)
        }
        let result = ChatTabStripLogic.close(openChatTabs, id: id, selectedID: selectedSession?.id)
        openChatTabs = result.tabs
        persistChatTabs()
        if let next = result.nextSelectedID {
            selectChatTab(id: next)
        } else if wasSelected {
            startNewTask(in: selectedWorkspace)
        }
    }

    /// Закрывает все НЕзакреплённые вкладки, кроме указанной.
    ///
    /// - Input: `keepID` — вкладка, которая остаётся (закреплённые выживают
    ///   в любом случае).
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: если выбранной была закрытая вкладка — выбор переходит на
    ///   ближайшую выжившую (справа, потом слева); если выжила выбранная —
    ///   выбор не трогаем; если не выжило ничего — стартовый экран проекта.
    /// - Dependencies: `ChatTabStripLogic.closeOthers`, `persistChatTabs`,
    ///   `selectChatTab`.
    @MainActor
    package func closeOtherChatTabs(keepID: String) {
        let result = ChatTabStripLogic.closeOthers(openChatTabs, keepID: keepID,
                                                    selectedID: selectedSession?.id)
        applyBulkClose(result)
    }

    /// Закрывает все НЕзакреплённые вкладки слева от указанной.
    @MainActor
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Закрывает все НЕзакреплённые вкладки слева от указанной.
    /// - Dependencies: `ChatTabStripLogic.closeToLeft`
    package func closeChatTabsToTheLeft(id: String) {
        let result = ChatTabStripLogic.closeToLeft(openChatTabs, id: id,
                                                    selectedID: selectedSession?.id)
        applyBulkClose(result)
    }

    /// Закрывает все вкладки СПРАВА от указанной; закреплённые справа выживают.
    ///
    /// - Input: `id` — вкладка, правее которой всё закрывается.
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: если выбранная вкладка попала под закрытие — выбор переходит
    ///   на ближайшую выжившую (справа некому → влево), иначе не трогается.
    /// - Dependencies: `ChatTabStripLogic.closeToRight`, `persistChatTabs`.
    @MainActor
    package func closeTabsToTheRight(id: String) {
        let result = ChatTabStripLogic.closeToRight(openChatTabs, id: id,
                                                     selectedID: selectedSession?.id)
        applyBulkClose(result)
    }

    /// Закрывает все незакреплённые вкладки. Закреплённые остаются.
    ///
    /// - Input: нет.
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: если текущий чат был среди закрытых — выбор переходит на
    ///   закреплённую/ближайшую выжившую, либо на стартовый экран проекта.
    /// - Dependencies: `ChatTabStripLogic.closeUnpinned`, `persistChatTabs`.
    @MainActor
    package func closeAllChatTabs() {
        let result = ChatTabStripLogic.closeUnpinned(openChatTabs, selectedID: selectedSession?.id)
        applyBulkClose(result)
    }

    /// Общий хвост для массовых закрытий: закрытые уходят в стек «недавно
    /// закрытых», список сохраняется, выбор переносится на выжившую вкладку.
    /// - Input: `result` — (tabs: [ChatTab], nextSelectedID: String?)
    /// - Output: нет
    /// - What: Общий хвост для массовых закрытий: закрытые уходят в стек «недавно закрытых», список сохраняется, выбор переносится на выжившую вкладку.
    /// - Dependencies: `ChatTab`
    private func applyBulkClose(_ result: (tabs: [ChatTab], nextSelectedID: String?)) {
        guard result.tabs != openChatTabs else { return }
        let survivingIDs = Set(result.tabs.map(\.id))
        let closed = openChatTabs.filter { !survivingIDs.contains($0.id) }
        pushRecentlyClosed(contentsOf: closed)
        openChatTabs = result.tabs
        persistChatTabs()
        applySelectionAfterBulkClose(result.nextSelectedID)
    }

    /// Закрепляет/открепляет вкладку. Закреплённые висят слева, первыми.
    @MainActor
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Закрепляет/открепляет вкладку. Закреплённые висят слева, первыми.
    /// - Dependencies: `ChatTabStripLogic.togglePin`
    package func toggleChatTabPin(id: String) {
        let updated = ChatTabStripLogic.togglePin(openChatTabs, id: id)
        guard updated != openChatTabs else { return }
        openChatTabs = updated
        persistChatTabs()
    }

    /// Кладёт закрытую вкладку в стек «недавно закрытых» (сверх лимита старые
    /// вытесняются) и сохраняет его. Позиция в полосе не запоминается:
    /// вернувшаяся вкладка встаёт в конец (закреплённая — в закреплённый блок).
    @MainActor
    /// - Input: `tab` — ChatTab
    /// - Output: нет
    /// - What: Кладёт закрытую вкладку в стек «недавно закрытых» (сверх лимита старые вытесняются) и сохраняет его. Позиция в полосе не запоминается: вернувшаяся вкладка встаёт в конец (закреплённая — в закреплённый блок).
    /// - Dependencies: `ChatTab`, `ChatTabStripLogic.pushRecentlyClosed`
    private func pushRecentlyClosed(_ tab: ChatTab) {
        recentlyClosedChatTabs = ChatTabStripLogic.pushRecentlyClosed(recentlyClosedChatTabs, tab)
        persistRecentlyClosed()
    }

    /// - Input: `tabs` — закрытые вкладки.
    /// - Output: нет.
    /// - What: кладёт каждую вкладку в стек «недавно закрытых» в исходном порядке.
    /// - Dependencies: `pushRecentlyClosed(tab)`.
    private func pushRecentlyClosed(contentsOf tabs: [ChatTab]) {
        for tab in tabs { pushRecentlyClosed(tab) }
    }

    /// Общий хвост для массовых закрытий: выбор следует за `nextSelectedID`
    /// либо сбрасывается на стартовый экран проекта.
    /// - Input: `nextSelectedID` — String?
    /// - Output: нет
    /// - What: Общий хвост для массовых закрытий: выбор следует за `nextSelectedID` либо сбрасывается на стартовый экран проекта.
    /// - Dependencies: нет
    private func applySelectionAfterBulkClose(_ nextSelectedID: String?) {
        let selectedGone = selectedSession.map { sel in !openChatTabs.contains { $0.id == sel.id } } ?? false
        if let next = nextSelectedID {
            selectChatTab(id: next)
        } else if selectedGone {
            startNewTask(in: selectedWorkspace)
        }
    }

    /// Сохраняет список открытых вкладок чатов в UserDefaults.
    ///
    /// - Input: нет
    /// - Output: нет
    /// - What: Кодирует openChatTabs через ChatTabStripLogic.encode и пишет по ключу ChatTabStripLogic.defaultsKey.
    /// - Dependencies: UserDefaults, ChatTabStripLogic
    package func persistChatTabs() {
        defaults.set(ChatTabStripLogic.encode(openChatTabs), forKey: ChatTabStripLogic.defaultsKey)
    }

    /// Сохраняет стек «недавно закрытых» вкладок (до 10 записей).
    /// - Input: нет
    /// - Output: нет
    /// - What: Сохраняет стек «недавно закрытых» вкладок (до 10 записей).
    /// - Dependencies: `ChatTabStripLogic.encode`, `ChatTabStripLogic.recentlyClosedDefaultsKey`
    func persistRecentlyClosed() {
        defaults.set(ChatTabStripLogic.encode(recentlyClosedChatTabs),
                     forKey: ChatTabStripLogic.recentlyClosedDefaultsKey)
    }
}
