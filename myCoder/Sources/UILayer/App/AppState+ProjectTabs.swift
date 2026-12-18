import Foundation

extension AppState {
    /// Открывает проект во вкладке и делает его текущим.
    ///
    /// - Input: id проекта или `ChatSession.standaloneProjectKey`.
    /// - Output: none.
    /// - What: то же, что `selectProjectTab` (выбор неоткрытой вкладки
    ///   открывает её); оставлен как явная точка входа для «+» и `tabs.open`.
    /// - Dependencies:`selectProjectTab`.
    @MainActor
    package func openProjectTab(id: String) {
        selectProjectTab(id: id)
    }

    /// Выбирает вкладку проекта.
    ///
    /// - Input: id проекта или `ChatSession.standaloneProjectKey`.
    /// - Output: `false`, если такого проекта нет (состояние не меняется).
    /// - What: решение 2026-11 — выбор неоткрытой вкладки ОТКРЫВАЕТ её
    ///   (раньше id попадал только в недавние и «внезапно» становился
    ///   открытым после следующего закрытия). Неизвестный id отклоняется.
    ///   Вкладка «без проекта» выбирает синтетический `standaloneWorkspace`
    ///   (его нет в `workspaces`), чтобы новый чат не ушёл в прошлый проект.
    /// - Dependencies:`ProjectTabStripLogic`, `selectWorkspace`.
    @MainActor
    @discardableResult
    package func selectProjectTab(id: String) -> Bool {
        let workspace: Workspace
        if id == ChatSession.standaloneProjectKey {
            workspace = standaloneWorkspace
        } else if let project = workspaces.first(where: { $0.id == id }) {
            workspace = project
        } else {
            return false
        }
        if !openProjectTabIDs.contains(id) { openProjectTabIDs.append(id) }
        recentProjectTabIDs = ProjectTabStripLogic.open(recentIDs: recentProjectTabIDs, id: id)
        persistTabs()
        selectWorkspace(workspace)
        return true
    }

    /// Закрывает вкладку; возвращает id вкладки, которая выбрана после закрытия.
    ///
    /// - What: id убирается из открытых и недавних списков независимо;
    ///   при закрытии выбранной вкладки выбирается открытая по недавности.
    ///   Закрытие последней вкладки проект не сбрасывает (так задумано).
    @MainActor
    @discardableResult
    /// - Input: `id` — String
    /// - Output: String?
    /// - What: Закрывает вкладку; возвращает id вкладки, которая выбрана после закрытия.
    /// - Dependencies: `ProjectTabStripLogic.close`
    package func closeProjectTab(id: String) -> String? {
        let selectedID = selectedWorkspace?.id ?? ""
        let result = ProjectTabStripLogic.close(
            openIDs: openProjectTabIDs,
            recentIDs: recentProjectTabIDs,
            selectedID: selectedID,
            closingID: id)
        openProjectTabIDs = result.openIDs
        recentProjectTabIDs = result.recentIDs
        persistTabs()
        if id == selectedID, let next = result.nextSelected {
            selectProjectTab(id: next)
        }
        return result.nextSelected
    }

    /// Создаёт новый чат проекта с настройками родителя.
    ///
    /// - Input: id проекта и id родительского чата (необязательно).
    /// - Output: id нового чата.
    /// - What: выбирает проект, создаёт чат и копирует модель/провайдера/
    ///   папку/ветку родителя того же проекта — в память, в базу программы
    ///   (переживает перезапуск) и в кэш сайдбара.
    /// - Dependencies:`createLocalSessionForSend`, `ProjectTabStripLogic`,
    ///   `DatabaseBridge.setSessionModel`, `DatabaseBridge.setSessionWorkingCopy`.
    @MainActor
    @discardableResult
    package func newChatFromProjectTab(id: String, parentSessionID: String?) -> String? {
        guard selectProjectTab(id: id) else { return nil }
        // После выбора проекта в `sessions` только чаты этого проекта:
        // родитель из другого проекта не найдётся и не наследуется.
        let parent = sessions.first { $0.id == parentSessionID }
        guard let newID = createLocalSessionForSend(title: L.t("New chat")),
              let index = sessions.firstIndex(where: { $0.id == newID }) else { return nil }
        if let parent {
            let inherited = ProjectTabStripLogic.inheritance(from: parent)
            sessions[index].directory = inherited.directory
            sessions[index].branch = inherited.branch
            sessions[index].providerID = inherited.providerID
            sessions[index].modelID = inherited.modelID
            databaseBridge.setSessionModel(
                sessionId: newID, modelID: inherited.modelID, providerID: inherited.providerID)
            databaseBridge.setSessionWorkingCopy(
                sessionId: newID, directory: inherited.directory, branch: inherited.branch)
            registerSessionInSidebar(sessions[index])
        }
        selectSession(sessions[index])
        return newID
    }

    /// Сохраняет открытые и недавние вкладки проектов в UserDefaults.
    ///
    /// - Input: нет
    /// - Output: нет
    /// - What: Пишет openProjectTabIDs и recentProjectTabIDs по ключам com.mycoder.openProjectTabs и com.mycoder.recentProjectTabs.
    /// - Dependencies: UserDefaults
    private func persistTabs() {
        defaults.set(openProjectTabIDs, forKey: "com.mycoder.openProjectTabs")
        defaults.set(recentProjectTabIDs, forKey: "com.mycoder.recentProjectTabs")
    }
}
