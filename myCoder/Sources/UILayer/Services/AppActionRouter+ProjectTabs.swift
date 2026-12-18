import Foundation

extension AppActionRouter {
    /// Открывает вкладку проекта и выбирает его.
    /// - Input: `params` — [String: Any], `appState` — AppState
    /// - Output: [String: Any]
    /// - What: Открывает вкладку проекта и выбирает его.
    /// - Dependencies: `AppState`, `ChatSession.standaloneProjectKey`
    package func openProjectTab(params: [String: Any], appState: AppState) -> [String: Any] {
        let id = params["id"] as? String ?? appState.selectedWorkspace?.id
            ?? ChatSession.standaloneProjectKey
        appState.openProjectTab(id: id)
        return ["ok": true, "id": id,
                "tabs": appState.openProjectTabIDs,
                "recent": appState.recentProjectTabIDs]
    }

    /// Выбирает вкладку проекта; неоткрытая вкладка при этом открывается,
    /// неизвестный проект — ошибка.
    /// - Input: `params` — [String: Any], `appState` — AppState
    /// - Output: [String: Any]
    /// - What: Выбирает вкладку проекта; неоткрытая вкладка при этом открывается, неизвестный проект — ошибка.
    /// - Dependencies: `AppState`, `AppActionError.notFound`
    package func selectProjectTab(params: [String: Any], appState: AppState) throws -> [String: Any] {
        let id = try requireString("id", params)
        guard appState.selectProjectTab(id: id) else {
            throw AppActionError.notFound("project tab \(id)")
        }
        return ["ok": true, "id": id, "tabs": appState.openProjectTabIDs]
    }

    /// Закрывает вкладку, выбирая соседнюю.
    /// - Input: `params` — [String: Any], `appState` — AppState
    /// - Output: [String: Any]
    /// - What: Закрывает вкладку, выбирая соседнюю.
    /// - Dependencies: `AppState`
    package func closeProjectTab(params: [String: Any], appState: AppState) throws -> [String: Any] {
        let id = try requireString("id", params)
        let next = appState.closeProjectTab(id: id)
        return ["ok": true, "closed": id, "next": next as Any,
                "tabs": appState.openProjectTabIDs]
    }

    /// Новый чат проекта с настройками родителя.
    /// - Input: `params` — [String: Any], `appState` — AppState
    /// - Output: [String: Any]
    /// - What: Новый чат проекта с настройками родителя.
    /// - Dependencies: `AppState`, `ChatSession.standaloneProjectKey`, `AppActionError.failed`
    package func newChatFromTab(params: [String: Any], appState: AppState) throws -> [String: Any] {
        let id = params["id"] as? String ?? appState.selectedWorkspace?.id
            ?? ChatSession.standaloneProjectKey
        let parentID = params["parentSessionID"] as? String ?? appState.selectedSession?.id
        guard let chatID = appState.newChatFromProjectTab(id: id, parentSessionID: parentID) else {
            throw AppActionError.failed("new project chat was not created")
        }
        return ["ok": true, "chatId": chatID, "projectID": id]
    }

    /// Текущее состояние полосы вкладок.
    /// - Input: `appState` — AppState
    /// - Output: [String: Any]
    /// - What: Текущее состояние полосы вкладок.
    /// - Dependencies: `AppState`, `NSNull`, `ProjectTabStripLogic.canChangeBeforeFirstMessage`
    package func projectTabsState(appState: AppState) -> [String: Any] {
        ["tabs": appState.openProjectTabIDs,
         "recent": appState.recentProjectTabIDs,
         "selected": appState.selectedWorkspace?.id ?? NSNull(),
         "canChangeBeforeFirstMessage": ProjectTabStripLogic.canChangeBeforeFirstMessage]
    }
}
