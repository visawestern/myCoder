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
    ///   чтобы черновик composer сохранялся в БД с первой буквы. Визард:
    ///   дополнительно пишет начальный черновик визарда (если его ещё нет —
    ///   ответы не перезаписываются), помечает проект «визард не окончен» и
    ///   открывает визард поверх чата.
    /// - Dependencies: `createProjectSession`, `selectSession`, `registerChatTab`,
    ///   `openSpecWizard`, `DatabaseBridge` (черновик визарда).
    @MainActor
    func openNewProjectTab(path: String, mode: ProjectCreationMode) {
        let normalized = ChatSession.normalizedPath(path)
        guard let workspace = workspaces.first(where: { ChatSession.normalizedPath($0.path) == normalized }) else { return }
        if mode == .wizard {
            if DatabaseBridge.shared.loadSpecWizardDraft(projectPath: normalized) == nil {
                _ = DatabaseBridge.shared.saveSpecWizardDraft(SpecWizardDraft(), projectPath: normalized)
            }
            unfinishedWizardPaths.insert(normalized)
        }
        let chat = createProjectSession(in: workspace, title: L.t("New chat"))
        selectSession(chat)
        registerChatTab(for: chat)
        if mode == .wizard { openSpecWizard(for: normalized) }
    }

    /// - Input: путь проекта.
    /// - Output: true — у проекта незаконченный визард (пометка на вкладках его чатов).
    /// - Dependencies: `unfinishedWizardPaths`.
    func isWizardUnfinished(projectPath: String) -> Bool {
        unfinishedWizardPaths.contains(ChatSession.normalizedPath(projectPath))
    }

    /// Пересчитывает пометки «визард не окончен» для проектов открытых вкладок.
    ///
    /// - Input: нет.
    /// - Output: нет; обновляет `unfinishedWizardPaths`.
    /// - What: проект помечен, если его черновик визарда в БД в статусе
    ///   `draft` и визард не закрыт в этом запуске. Вызывается при старте,
    ///   чтобы пометка пережила перезапуск.
    /// - Dependencies: `DatabaseBridge.loadSpecWizardDraft`, `dismissedSpecWizardPaths`.
    @MainActor
    func refreshUnfinishedWizards() {
        let paths = Set(openChatTabs.map(\.directory)
            .filter { $0 != ChatSession.standaloneProjectKey && !$0.isEmpty }
            .map(ChatSession.normalizedPath))
        let unfinished = paths.filter { path in
            !dismissedSpecWizardPaths.contains(path)
                && DatabaseBridge.shared.loadSpecWizardDraft(projectPath: path)?.status == .draft
        }
        if unfinished != unfinishedWizardPaths { unfinishedWizardPaths = unfinished }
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
