import Foundation

extension AppState {
    /// Открывает проект во вкладке и делает его текущим.
    ///
    /// - Input: id проекта или `ChatSession.standaloneProjectKey`.
    /// - Output: none.
    /// - What: обновляет порядок недавних и выбирает workspace.
    /// - Dependencies:`ProjectTabStripLogic`, `selectWorkspace`.
    @MainActor
    func openProjectTab(id: String) {
        if !openProjectTabIDs.contains(id) { openProjectTabIDs.append(id) }
        selectProjectTab(id: id)
    }

    /// Выбирает вкладку проекта.
    @MainActor
    func selectProjectTab(id: String) {
        recentProjectTabIDs = ProjectTabStripLogic.open(recentIDs: recentProjectTabIDs, id: id)
        persistTabs()
        if id == ChatSession.standaloneProjectKey {
            selectedSession = nil
            if let workspace = workspaces.first(where: { $0.id == id }) {
                selectWorkspace(workspace)
            }
            return
        }
        guard let workspace = workspaces.first(where: { $0.id == id }) else { return }
        selectWorkspace(workspace)
    }

    /// Закрывает вкладку; возвращает id соседней вкладки, если она была текущей.
    @MainActor
    @discardableResult
    func closeProjectTab(id: String) -> String? {
        let result = ProjectTabStripLogic.close(
            recentIDs: recentProjectTabIDs,
            selectedID: selectedWorkspace?.id ?? "",
            closingID: id)
        openProjectTabIDs = result.tabs
        recentProjectTabIDs = result.tabs
        persistTabs()
        if let next = result.nextSelected, next != ChatSession.standaloneProjectKey {
            selectProjectTab(id: next)
        } else if result.nextSelected == ChatSession.standaloneProjectKey {
            selectProjectTab(id: result.nextSelected!)
        }
        return result.nextSelected
    }

    /// Создаёт новый чат проекта с настройками родителя.
    ///
    /// - Input: id проекта и id родительского чата (необязательно).
    /// - Output: id нового чата.
    /// - What: выбирает проект, создаёт чат и копирует модель/провайдера/папку.
    /// - Dependencies:`createLocalSessionForSend`, `ProjectTabStripLogic`.
    @MainActor
    @discardableResult
    func newChatFromProjectTab(id: String, parentSessionID: String?) -> String? {
        openProjectTab(id: id)
        let parent = sessions.first { $0.id == parentSessionID }
        guard let newID = createLocalSessionForSend(title: "Новый чат"),
              let index = sessions.firstIndex(where: { $0.id == newID }) else { return nil }
        if let parent {
            let inherited = ProjectTabStripLogic.inheritance(from: parent)
            sessions[index].directory = inherited.directory
            sessions[index].branch = inherited.branch
            sessions[index].providerID = inherited.providerID
            sessions[index].modelID = inherited.modelID
        }
        selectSession(sessions[index])
        return newID
    }

    private func persistTabs() {
        defaults.set(openProjectTabIDs, forKey: "com.mycoder.openProjectTabs")
        defaults.set(recentProjectTabIDs, forKey: "com.mycoder.recentProjectTabs")
    }
}
