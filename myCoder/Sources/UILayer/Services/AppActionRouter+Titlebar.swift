import AppKit

extension AppActionRouter {
    /// Диагностика строки заголовка окна (`ui.titlebar`).
    ///
    /// - Input: состояние приложения.
    /// - Output: заголовок окна, скрыт ли он, есть ли toolbar, открытые
    ///   вкладки чатов и выбранный чат.
    /// - What: позволяет проверить вкладки в заголовке без скриншота.
    /// - Dependencies: AppKit, `AppState.openChatTabs`.
    @MainActor
    package func titlebarState(appState: AppState) -> [String: Any] {
        let window = NSApplication.shared.keyWindow
            ?? NSApplication.shared.windows.first { $0.isVisible }
        let windowWidth = Double(window?.frame.width ?? 0)
        let layout = TitlebarTabsLogic.carouselLayout(
            windowWidth: CGFloat(windowWidth),
            count: appState.openChatTabs.count,
            start: 0)
        return [
            "windowTitle": window?.title ?? "",
            "titleHidden": window?.titleVisibility == .hidden,
            "hasToolbar": window?.toolbar != nil,
            "chatTabs": appState.openChatTabs.map { ["id": $0.id, "title": $0.title] },
            "selectedChat": appState.selectedSession?.id ?? NSNull(),
            "stripWindowWidth": windowWidth,
            "stripAvailableWidth": Double(layout.stripWidth),
            "stripViewportWidth": Double(layout.viewportWidth),
            "stripContentWidth": Double(layout.totalWidth),
            "stripVisibleCount": layout.visibleCount,
            "stripTabWidth": Double(layout.tabWidth),
            "stripHasOverflow": layout.hasOverflow,
            "stripShowsArrows": layout.showsArrows,
            "stripTabsPerRowLimit": TitlebarTabsLogic.tabsPerRowLimit
        ]
    }
}
