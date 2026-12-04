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
    func registerChatTab(for session: ChatSession) {
        guard session.parentSessionID == nil else { return }
        let tab = ChatTab(id: session.id, title: session.title, directory: session.directory)
        let updated = ChatTabStripLogic.open(openChatTabs, tab)
        guard updated != openChatTabs else { return }
        openChatTabs = updated
        persistChatTabs()
    }

    /// Живой чат для вкладки, если он уже загружен в память.
    @MainActor
    func liveSession(forChatTab id: String) -> ChatSession? {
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
    func selectChatTab(id: String) {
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
    @MainActor
    func closeChatTab(id: String) {
        let wasSelected = selectedSession?.id == id
        let result = ChatTabStripLogic.close(openChatTabs, id: id, selectedID: selectedSession?.id)
        openChatTabs = result.tabs
        persistChatTabs()
        if let next = result.nextSelectedID {
            selectChatTab(id: next)
        } else if wasSelected {
            startNewTask(in: selectedWorkspace)
        }
    }

    /// Закрывает все вкладки, кроме указанной.
    ///
    /// - Input: `keepID` — вкладка, которая остаётся.
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: если выбранной была другая вкладка — выбор переходит на
    ///   оставшуюся; если уже выбрана она — выбор не трогаем.
    /// - Dependencies: `ChatTabStripLogic.closeAllExcept`, `persistChatTabs`,
    ///   `selectChatTab`.
    @MainActor
    func closeOtherChatTabs(keepID: String) {
        let updated = ChatTabStripLogic.closeAllExcept(openChatTabs, id: keepID)
        guard updated != openChatTabs else { return }
        let selectedWasOther = selectedSession.map { $0.id != keepID } ?? false
        openChatTabs = updated
        persistChatTabs()
        if selectedWasOther { selectChatTab(id: keepID) }
    }

    /// Закрывает все вкладки чатов.
    ///
    /// - Input: нет.
    /// - Output: нет; список вкладок сохраняется.
    /// - What: если текущий чат был среди закрытых — открывается стартовый
    ///   экран текущего проекта.
    /// - Dependencies: `persistChatTabs`, `startNewTask`.
    @MainActor
    func closeAllChatTabs() {
        guard !openChatTabs.isEmpty else { return }
        let selectedWasOpen = selectedSession.map { session in
            openChatTabs.contains { $0.id == session.id }
        } ?? false
        openChatTabs = []
        persistChatTabs()
        if selectedWasOpen { startNewTask(in: selectedWorkspace) }
    }

    /// Закрывает все вкладки справа от указанной (сама остаётся).
    ///
    /// - Input: `id` — вкладка, правее которой всё закрывается.
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: текущая вкладка не меняется: если она была среди закрытых,
    ///   `closeChatTab` уже выбрал бы соседку — здесь такого нет.
    /// - Dependencies: `ChatTabStripLogic.closeTabsToTheRight`, `persistChatTabs`.
    @MainActor
    func closeTabsToTheRight(id: String) {
        let updated = ChatTabStripLogic.closeTabsToTheRight(openChatTabs, id: id)
        guard updated != openChatTabs else { return }
        openChatTabs = updated
        persistChatTabs()
    }

    /// Убирает вкладку удалённого/архивированного чата, не трогая выбор.
    ///
    /// - Input: `id` — номер чата.
    /// - Output: нет; список вкладок сохраняется, если изменился.
    /// - What: выбор следующего чата остаётся за кодом удаления — здесь только
    ///   вкладка, чтобы она не висела до клика.
    /// - Dependencies: `persistChatTabs`.
    @MainActor
    func dropChatTab(id: String) {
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
    func pruneDeletedChatTabs() {
        let pruned = ChatTabStripLogic.pruningDeleted(
            openChatTabs,
            isLive: { self.liveSession(forChatTab: $0) != nil },
            existsInStore: { DatabaseBridge.shared.sessionExistence(id: $0) })
        guard pruned != openChatTabs else { return }
        openChatTabs = pruned
        persistChatTabs()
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
    func openNewProjectTab(path: String, mode: ProjectCreationMode) {
        let normalized = ChatSession.normalizedPath(path)
        guard let workspace = workspaces.first(where: { ChatSession.normalizedPath($0.path) == normalized }) else { return }
        let chat = createProjectSession(in: workspace, title: L.t("New chat"))
        if mode == .wizard { linkWizardChat(projectPath: normalized, chatID: chat.id) }
        selectSession(chat)
        registerChatTab(for: chat)
    }

    /// «+» в строке заголовка: новый чат в текущем проекте.
    @MainActor
    func newChatFromTitlebar() {
        startNewTask(in: selectedWorkspace)
    }

    /// Сохраняет список открытых вкладок чатов в UserDefaults.
    ///
    /// - Input: нет
    /// - Output: нет
    /// - What: Кодирует openChatTabs через ChatTabStripLogic.encode и пишет по ключу ChatTabStripLogic.defaultsKey.
    /// - Dependencies: UserDefaults, ChatTabStripLogic
    private func persistChatTabs() {
        defaults.set(ChatTabStripLogic.encode(openChatTabs), forKey: ChatTabStripLogic.defaultsKey)
    }
}
