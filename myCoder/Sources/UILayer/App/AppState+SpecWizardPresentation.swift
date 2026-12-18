import Foundation

/// Показ визарда настройки проекта: визард живёт в своём чате.
extension AppState {
    /// Путь проекта, визард которого сейчас на экране, или nil — на экране чат.
    ///
    /// - Output: путь или nil.
    /// - What: вычисляется из выбора через `SpecWizardPresentationLogic`.
    /// - Dependencies: `activeSpecWizardProjectPath`, `specWizardHostSessionID`,
    ///   `selectedWorkspace`, `selectedSession`.
    package var presentedSpecWizardPath: String? {
        SpecWizardPresentationLogic.presentedPath(
            activePath: activeSpecWizardProjectPath,
            hostSessionID: specWizardHostSessionID,
            selectedWorkspacePath: selectedWorkspace?.path,
            selectedSessionID: selectedSession?.id)
    }

    /// Открывает визард проекта поверх чата `sessionID` (nil — стартовый экран).
    ///
    /// - Input: путь проекта, чат-хозяин.
    /// - Output: нет.
    /// - Dependencies: `activeSpecWizardProjectPath`, `specWizardHostSessionID`.
    /// - Input: `path` — String, `sessionID` — String?
    /// - Output: нет
    /// - What: Открывает визард проекта поверх чата `sessionID` (nil — стартовый экран).
    /// - Dependencies: `ChatSession.normalizedPath`
    package func presentSpecWizard(path: String, over sessionID: String?) {
        activeSpecWizardProjectPath = ChatSession.normalizedPath(path)
        specWizardHostSessionID = sessionID
    }

    /// Гасит визард, когда выбор ушёл с его чата-хозяина.
    ///
    /// - Input: нет.
    /// - Output: нет.
    /// - What: вызывается при каждой смене выбранного чата (`selectedSession`
    ///   didSet) — одна точка для сайдбара, вкладок, «+», REST и уведомлений.
    ///   Визард при этом не завершается: вход в его чат покажет его снова.
    /// - Dependencies: `selectedSession`, `specWizardHostSessionID`.
    package func hideSpecWizardIfHostLeft() {
        guard activeSpecWizardProjectPath != nil,
              selectedSession?.id != specWizardHostSessionID else { return }
        activeSpecWizardProjectPath = nil
        specWizardHostSessionID = nil
    }

    /// Показывает незаконченный визард, если выбран его чат.
    ///
    /// - Input: выбранный чат.
    /// - Output: нет.
    /// - Dependencies: `unfinishedWizardChats`, `dismissedSpecWizardPaths`.
    /// - Input: `session` — ChatSession
    /// - Output: нет
    /// - What: Показывает незаконченный визард, если выбран его чат.
    /// - Dependencies: `ChatSession`
    package func presentSpecWizardIfWizardChat(_ session: ChatSession) {
        guard let path = unfinishedWizardChats.first(where: { $0.value == session.id })?.key,
              !dismissedSpecWizardPaths.contains(path) else { return }
        presentSpecWizard(path: path, over: session.id)
    }

    /// - Input: id чата.
    /// - Output: true — чат визарда, который ещё не окончен (пометка на вкладке).
    /// - Dependencies: `unfinishedWizardChats`.
    /// - What: true, если id есть среди незаконченных чатов визарда.
    package func isWizardChat(id: String) -> Bool {
        unfinishedWizardChats.values.contains(id)
    }

    /// - Input: путь проекта.
    /// - Output: true — у проекта незаконченный визард со своим чатом.
    /// - Dependencies: `unfinishedWizardChats`.
    /// - What: true, если у нормализованного пути проекта есть незаконченный визард.
    package func isWizardUnfinished(projectPath: String) -> Bool {
        unfinishedWizardChats[ChatSession.normalizedPath(projectPath)] != nil
    }

    /// Привязывает чат к визарду нового проекта.
    ///
    /// - Input: путь проекта, id чата.
    /// - Output: нет.
    /// - What: пишет начальный черновик визарда (если его нет — ответы не
    ///   перезаписываются) и постоянную связь «проект → чат визарда».
    /// - Dependencies: `DatabaseBridge` (черновик), `WizardChatLinkStore`.
    package func linkWizardChat(projectPath: String, chatID: String) {
        let path = ChatSession.normalizedPath(projectPath)
        if databaseBridge.loadSpecWizardDraft(projectPath: path) == nil {
            _ = databaseBridge.saveSpecWizardDraft(SpecWizardDraft(), projectPath: path)
        }
        WizardChatLinkStore.link(projectPath: path, chatID: chatID, defaults: defaults)
        dismissedSpecWizardPaths.remove(path)
        unfinishedWizardChats[path] = chatID
    }

    /// Забывает связь визарда с удалённым чатом.
    ///
    /// - Input: id чата.
    /// - Output: нет.
    /// - What: удалить чат визарда — отказаться от визарда (как «Завершить
    ///   настройку»): черновик помечается `forced`, ответы в нём сохраняются,
    ///   но визард больше не всплывает ни на стартовом экране, ни после
    ///   перезапуска.
    /// - Dependencies: `WizardChatLinkStore`, `DatabaseBridge` (черновик), `unfinishedWizardChats`.
    package func forgetWizardChat(id: String) {
        if let path = WizardChatLinkStore.removeChat(id: id, defaults: defaults) {
            unfinishedWizardChats[path] = nil
            dismissedSpecWizardPaths.insert(path)
            if var draft = databaseBridge.loadSpecWizardDraft(projectPath: path), draft.status == .draft {
                draft.status = .forced
                _ = databaseBridge.saveSpecWizardDraft(draft, projectPath: path)
            }
        }
        if specWizardHostSessionID == id {
            activeSpecWizardProjectPath = nil
            specWizardHostSessionID = nil
        }
    }

    /// Пересчитывает незаконченные визарды по сохранённым связям.
    ///
    /// - Input: нет.
    /// - Output: нет; обновляет `unfinishedWizardChats`.
    /// - What: визард незаконченный, если его черновик в БД в статусе `draft`
    ///   и он не закрыт в этом запуске. Если выбран чат визарда — показывает
    ///   визард (выбор мог восстановиться раньше загрузки связей).
    /// - Dependencies: `WizardChatLinkStore`, `DatabaseBridge.loadSpecWizardDraft`.
    @MainActor
    package func refreshUnfinishedWizards() {
        let unfinished = SpecWizardPresentationLogic.unfinishedChats(
            links: WizardChatLinkStore.links(defaults: defaults)) { path in
                !dismissedSpecWizardPaths.contains(path)
                    && databaseBridge.loadSpecWizardDraft(projectPath: path)?.status == .draft
            }
        if unfinished != unfinishedWizardChats { unfinishedWizardChats = unfinished }
        if let session = selectedSession { presentSpecWizardIfWizardChat(session) }
    }
}
