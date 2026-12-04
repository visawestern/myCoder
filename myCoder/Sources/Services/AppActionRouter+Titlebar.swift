import AppKit

extension AppActionRouter {
    /// Диагностика строки заголовка окна (`ui.titlebar`).
    ///
    /// - Input: состояние приложения.
    /// - Output: заголовок окна, скрыт ли он, есть ли toolbar, открытые
    ///   вкладки чатов и выбранный чат.
    /// - What: позволяет проверить вкладки в заголовке без скриншота.
    ///   Плюс раскладка полосы: без неё живую полосу не проверить — при
    ///   15 вкладках вкладки исчезали из тулбара, а диагностика молчала.
    ///   Считает ровно то, что рисует `NativeTitlebarTabsContent`.
    /// - Dependencies: AppKit, `AppState.openChatTabs`, `TitlebarTabsLogic`.
    @MainActor
    func titlebarState(appState: AppState) -> [String: Any] {
        let window = NSApplication.shared.keyWindow
            ?? NSApplication.shared.windows.first { $0.isVisible }
        let windowWidth = window?.frame.width ?? 0
        let available = TitlebarTabsLogic.stripWidth(windowWidth: windowWidth)
        let viewport = TitlebarTabsLogic.tabsViewportWidth(available: available)
        let count = appState.openChatTabs.count
        let layout = TitlebarTabsLogic.layout(available: viewport, count: count)
        let visibleCount = min(layout.rows.first ?? 0, count)
        return [
            "windowTitle": window?.title ?? "",
            "titleHidden": window?.titleVisibility == .hidden,
            "hasToolbar": window?.toolbar != nil,
            "chatTabs": appState.openChatTabs.map { ["id": $0.id, "title": $0.title] },
            "selectedChat": appState.selectedSession?.id ?? NSNull(),
            // Раскладка полосы: окно, полоса, прокручиваемая часть, ряды,
            // сколько вкладок видно без прокрутки и ширина одной вкладки.
            "stripWindowWidth": windowWidth,
            "stripAvailable": available,
            "stripViewportWidth": viewport,
            "stripTabCount": count,
            "stripRows": layout.rows,
            "stripVisibleCount": visibleCount,
            "stripTabWidth": layout.width
        ]
    }
}
