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
