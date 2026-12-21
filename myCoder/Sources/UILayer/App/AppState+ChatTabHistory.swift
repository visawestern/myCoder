import Foundation

/// Возврат закрытых вкладок, очистка и новые вкладки проекта.
extension AppState {
    /// Возвращает последнюю закрытую вкладку (меню «Вернуть закрытую вкладку»).
    ///
    /// - What: пропускает записи на чат, который уже открыт или которого
    ///   больше нет в базе; возвращает первую восстанавливаемую. Если таких
    ///   нет — сообщает об этом и очищает стек от мёртвых записей.
    /// - Dependencies: `ChatTabStripLogic.inserting`, the window's `databaseBridge`,
    ///   `selectChatTab`.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Возвращает последнюю закрытую вкладку (меню «Вернуть закрытую вкладку»).
    /// - Dependencies: `databaseBridge`, `ChatTabStripLogic.inserting`, `selectChatTab`.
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
            if liveSession(forChatTab: entry.id) == nil {
                guard let exists = databaseBridge.sessionExistence(id: entry.id) else {
                    // Keep the original stack intact so reopening can be retried.
                    shellActionNotice = L.t("Chat storage is unavailable. Try again later.")
                    shellActionNoticeTone = .warning
                    return
                }
                guard exists else { continue }
            }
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
    ///   the window's `databaseBridge`.
    @MainActor
    package func pruneDeletedChatTabs() {
        let pruned = ChatTabStripLogic.pruningDeleted(
            openChatTabs,
            isLive: { self.liveSession(forChatTab: $0) != nil },
            existsInStore: { self.databaseBridge.sessionExistence(id: $0) })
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
    /// - Dependencies: the window's `databaseBridge`.
    package func pruneRecentlyClosedTabs() {
        let pruned = recentlyClosedChatTabs.filter { tab in
            liveSession(forChatTab: tab.id) != nil
                || databaseBridge.sessionExistence(id: tab.id) != false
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
}
