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
        if tab.kind == .wizard {
            selectWizardTab(tab)
            return
        }
        // Чат без проекта не принадлежит ни одному проекту, и selectSession
        // проект не сменит — без этого на экране оставался прежний проект
        // (и его визард поверх чата).
        if tab.directory == ChatSession.standaloneProjectKey,
           selectedWorkspace?.id != ChatSession.standaloneProjectKey {
            selectNoProject()
        }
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
        let selectedID = selectedChatTabID
        let wasSelected = selectedID == id
        let result = ChatTabStripLogic.close(openChatTabs, id: id, selectedID: selectedID)
        openChatTabs = result.tabs
        persistChatTabs()
        if let next = result.nextSelectedID {
            selectChatTab(id: next)
        } else if wasSelected {
            startNewTask(in: selectedWorkspace)
        }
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
            isLive: { self.isChatTabAlive(id: $0) },
            existsInStore: { id in
                id.hasPrefix(ChatTabStripLogic.wizardTabPrefix)
                    ? false : DatabaseBridge.shared.sessionExistence(id: id)
            })
        guard pruned != openChatTabs else { return }
        openChatTabs = pruned
        persistChatTabs()
    }

    /// Id выбранной вкладки: открытый чат, а без него — визард текущего проекта.
    ///
    /// - Output: id вкладки или nil (стартовый экран без вкладки).
    /// - What: визард закрывает собой весь чат проекта, поэтому пока он
    ///   открыт для выбранного проекта, выбрана его вкладка.
    /// - Dependencies: `selectedSession`, `activeSpecWizardProjectPath`, `selectedWorkspace`.
    var selectedChatTabID: String? {
        if let wizardPath = activeSpecWizardProjectPath,
           let workspace = selectedWorkspace,
           ChatSession.normalizedPath(workspace.path) == wizardPath,
           openChatTabs.contains(where: { $0.id == ChatTabStripLogic.wizardTabID(projectPath: wizardPath) }) {
            return ChatTabStripLogic.wizardTabID(projectPath: wizardPath)
        }
        return selectedSession?.id
    }

    /// Сразу после создания проекта открывает для него вкладку.
    ///
    /// - Input: `path` — папка нового проекта; `mode` — пустой проект или визард.
    /// - Output: нет.
    /// - What: визард — открывает визард и вкладку «Новый визард» (ответы
    ///   визарда хранит его черновик в БД проекта); пустой проект — создаёт
    ///   чат проекта «Новый чат» и выбирает его, чтобы черновик composer
    ///   сохранялся в БД с первой буквы. Повторный вызов вкладку не дублирует.
    /// - Dependencies: `openSpecWizard`, `createProjectSession`, `selectSession`,
    ///   `registerChatTab`, `ChatTabStripLogic`.
    @MainActor
    func openNewProjectTab(path: String, mode: ProjectCreationMode) {
        let normalized = ChatSession.normalizedPath(path)
        guard let workspace = workspaces.first(where: { ChatSession.normalizedPath($0.path) == normalized }) else { return }
        switch mode {
        case .wizard:
            // Чат прошлого проекта не должен оставаться выбранным под визардом.
            selectedSession = nil
            openSpecWizard(for: normalized)
            let tab = ChatTab(id: ChatTabStripLogic.wizardTabID(projectPath: normalized),
                              title: workspace.name, directory: normalized, kind: .wizard)
            openChatTabs = ChatTabStripLogic.open(openChatTabs, tab)
            persistChatTabs()
        case .empty:
            let chat = createProjectSession(in: workspace, title: L.t("New chat"))
            selectSession(chat)
            registerChatTab(for: chat)
        }
    }

    /// Открывает визард вкладки; завершённый визард закрывает свою вкладку.
    ///
    /// - Input: вкладка визарда.
    /// - Output: нет.
    /// - What: выбирает проект и снова открывает визард (его ответы
    ///   восстанавливаются из черновика в БД проекта). Если проекта нет или
    ///   визард уже завершён — вкладка закрывается.
    /// - Dependencies: `selectWorkspace`, `openSpecWizard`, `DatabaseBridge.loadSpecWizardDraft`.
    @MainActor
    private func selectWizardTab(_ tab: ChatTab) {
        let path = tab.directory
        guard let workspace = workspaces.first(where: { ChatSession.normalizedPath($0.path) == path }) else {
            closeChatTab(id: tab.id)
            return
        }
        if let draft = DatabaseBridge.shared.loadSpecWizardDraft(projectPath: path), draft.status != .draft {
            closeChatTab(id: tab.id)
            return
        }
        if selectedWorkspace?.id != workspace.id { selectWorkspace(workspace) }
        selectedSession = nil
        openSpecWizard(for: path)
    }

    /// - Input: id вкладки.
    /// - Output: true — объект вкладки точно жив (чат загружен; у визарда — проект открыт).
    /// - Dependencies: `liveSession`, `workspaces`.
    @MainActor
    private func isChatTabAlive(id: String) -> Bool {
        if let tab = openChatTabs.first(where: { $0.id == id }), tab.kind == .wizard {
            return workspaces.contains { ChatSession.normalizedPath($0.path) == tab.directory }
        }
        return liveSession(forChatTab: id) != nil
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
