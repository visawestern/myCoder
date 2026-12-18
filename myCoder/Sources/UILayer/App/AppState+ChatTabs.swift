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
    /// - Dependencies: `selectSession`, `DatabaseBridge.sessionExists`.
    @MainActor
    package func selectChatTab(id: String) {
        guard let tab = openChatTabs.first(where: { $0.id == id }) else { return }
        if let live = liveSession(forChatTab: id) {
            selectSession(live)
            return
        }
        guard DatabaseBridge.shared.sessionExists(id: id) else {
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

    /// Возвращает последнюю закрытую вкладку (меню «Вернуть закрытую вкладку»).
    ///
    /// - What: пропускает записи на чат, который уже открыт или которого
    ///   больше нет в базе; возвращает первую восстанавливаемую. Если таких
    ///   нет — сообщает об этом и очищает стек от мёртвых записей.
    /// - Dependencies: `ChatTabStripLogic.inserting`, `DatabaseBridge.sessionExists`,
    ///   `selectChatTab`.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Возвращает последнюю закрытую вкладку (меню «Вернуть закрытую вкладку»).
    /// - Dependencies: `DatabaseBridge.shared`, `ChatTabStripLogic.inserting`, `No`
    package func reopenClosedChatTab() {
        var stack = recentlyClosedChatTabs
        while let entry = stack.popLast() {
            // Уже открыт — просто выбираем его; запись выбрасываем.
            if openChatTabs.contains(where: { $0.id == entry.id }) {
                recentlyClosedChatTabs = stack
                persistRecentlyClosed()
                selectChatTab(id: entry.id)
                return
            }
            let exists = liveSession(forChatTab: entry.id) != nil
                || DatabaseBridge.shared.sessionExists(id: entry.id)
            // Мёртвая запись: молча выбрасывается, пробуем следующую.
            guard exists else { continue }
            openChatTabs = ChatTabStripLogic.inserting(openChatTabs, entry,
                                                        at: openChatTabs.count)
            recentlyClosedChatTabs = stack
            persistChatTabs()
            persistRecentlyClosed()
            selectChatTab(id: entry.id)
            return
        }
        // Ничего не восстановилось: стек пуст или состоял из мёртвых записей.
        recentlyClosedChatTabs = []
        persistRecentlyClosed()
        shellActionNotice = L.t("No closed tabs to restore.")
        shellActionNoticeTone = .warning
    }

    /// Убирает вкладку удалённого/архивированного чата, не трогая выбор.
    ///
    /// - Input: `id` — номер чата.
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: выбор следующего чата остаётся за кодом удаления — здесь только
    ///   вкладка, чтобы она не висела до клика. Удалённая вкладка в стек
    ///   «недавно закрытых» не попадает: возвращать её нечего.
    /// - Dependencies: `persistChatTabs`.
    @MainActor
    package func dropChatTab(id: String) {
        guard openChatTabs.contains(where: { $0.id == id }) else { return }
        openChatTabs.removeAll { $0.id == id }
        persistChatTabs()
    }

    /// Вычищает вкладки чатов, удалённых в другом месте (пачкой, в другом
    /// окне, до перезапуска).
    ///
    /// - Input: нет.
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: вкладка уходит, только если чат не загружен и БД точно
    ///   ответила «нет»; при ошибке БД вкладка остаётся.
    /// - Dependencies: `ChatTabStripLogic.pruningDeleted`, `liveSession`,
    ///   `DatabaseBridge.sessionExistence`.
    @MainActor
    package func pruneDeletedChatTabs() {
        let pruned = ChatTabStripLogic.pruningDeleted(
            openChatTabs,
            isLive: { self.liveSession(forChatTab: $0) != nil },
            existsInStore: { DatabaseBridge.shared.sessionExistence(id: $0) })
        guard pruned != openChatTabs else { return }
        openChatTabs = pruned
        persistChatTabs()
    }

    /// То же для стека «недавно закрытых»: мёртвые записи не должны
    /// воскреснуть после рестарта.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: То же для стека «недавно закрытых»: мёртвые записи не должны воскреснуть после рестарта.
    /// - Dependencies: `DatabaseBridge.shared`
    package func pruneRecentlyClosedTabs() {
        let pruned = recentlyClosedChatTabs.filter { tab in
            liveSession(forChatTab: tab.id) != nil
                || DatabaseBridge.shared.sessionExistence(id: tab.id) != false
        }
        guard pruned != recentlyClosedChatTabs else { return }
        recentlyClosedChatTabs = pruned
        persistRecentlyClosed()
    }

    /// Сразу после создания проекта открывает для него чат со своей вкладкой.
    ///
    /// - Input: `path` — папка нового проекта; `mode` — пустой проект или визард.
    /// - Output: нет.
    /// - What: в обоих режимах создаёт и выбирает чат проекта «Новый чат»,
    ///   чтобы черновик composer сохранялся в БД с первой буквы. Визард
    ///   привязывается к этому чату: виден, пока выбран этот чат, а на его
    ///   вкладке пометка «визард не окончен».
    /// - Dependencies: `createProjectSession`, `linkWizardChat`, `selectSession`,
    ///   `registerChatTab`.
    @MainActor
    package func openNewProjectTab(path: String, mode: ProjectCreationMode) {
        let normalized = ChatSession.normalizedPath(path)
        guard let workspace = workspaces.first(where: { ChatSession.normalizedPath($0.path) == normalized }) else { return }
        let chat = createProjectSession(in: workspace, title: L.t("New chat"))
        if mode == .wizard { linkWizardChat(projectPath: normalized, chatID: chat.id) }
        selectSession(chat)
        registerChatTab(for: chat)
    }

    /// «+» в строке заголовка: новый чат в текущем проекте.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: «+» в строке заголовка: новый чат в текущем проекте.
    /// - Dependencies: нет
    package func newChatFromTitlebar() {
        startNewTask(in: selectedWorkspace)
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
    private func persistRecentlyClosed() {
        defaults.set(ChatTabStripLogic.encode(recentlyClosedChatTabs),
                     forKey: ChatTabStripLogic.recentlyClosedDefaultsKey)
    }
}
