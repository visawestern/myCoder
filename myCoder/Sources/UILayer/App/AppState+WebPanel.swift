import AppKit
import Foundation

/// Панель веб-провайдера и связи удалённых чатов.
///
/// Здесь нет WebKit: страницу показывает AntiBrowser через каст
/// (`CastPanelHost` / `BrowserCastView`), а этот файл только хранит, какая
/// вкладка провайдера должна быть видна в текущем чате.
extension AppState {
    /// Ensure the provider's page is surfaced in the visible browser panel.
    /// Call when a WEB provider turn starts.
    @MainActor
    /// - Input: `config` — WebProviderConfig, `projectID` — String, `chatID` — String
    /// - Output: нет
    /// - What: Ensure the provider's page is surfaced in the visible browser panel. Call when a WEB provider turn starts.
    /// - Dependencies: `WebProviderConfig`, `WebBrowserPanelConfig`
    package func showWebBrowserPanel(for config: WebProviderConfig,
                             projectID: String,
                             chatID: String) {
        webBrowserPanelConfig = WebBrowserPanelConfig(
            providerID: config.id,
            providerName: config.displayName,
            projectID: projectID,
            chatID: chatID
        )
        webBrowserLastProviderID = config.id
        // Selecting a tab never starts capture; manual capture survives hide.
        webBrowserCast.activate(webBrowserPanelConfig)
    }

    /// Show a specific browser tab (the CHROMECAST thumbnail was clicked).
    /// Reuses the same live AntiBrowser tab — no new page, no new login.
    ///
    /// - Parameter config: tab identity to surface.
    @MainActor
    /// - Input: `config` — WebBrowserPanelConfig
    /// - Output: нет
    /// - What: Show a specific browser tab (the CHROMECAST thumbnail was clicked). Reuses the same live AntiBrowser tab — no new page, no new login.
    /// - Dependencies: `WebBrowserPanelConfig`
    package func openWebBrowserPanel(_ config: WebBrowserPanelConfig) {
        guard webBrowserCast.activate(config) else { return }
        webBrowserPanelConfig = config
        webBrowserLastProviderID = config.providerID
    }

    /// - Input: origin captured by the visible browser controls.
    /// - Output: whether this exact browser panel still belongs to the active chat.
    /// - What: a delayed picker/menu action cannot affect another chat or panel.
    /// - Dependencies: reusableBrowserCast.
    @MainActor
    package func ownsVisibleBrowserTab(_ origin: WebBrowserPanelConfig) -> Bool {
        webBrowserPanelConfig == origin && webBrowserCast.config == origin
            && Self.reusableBrowserCast(origin, workspace: selectedWorkspace, session: selectedSession) == origin
    }

    /// - Input: captured visible tab.
    /// - Output: selects a new sibling if the local extra-tab cap allows it.
    /// - What: only a user button allocates a sibling ID; the page remains passive.
    /// - Dependencies: WebBrowserCastStore.
    @MainActor
    package func addBrowserTab(from origin: WebBrowserPanelConfig) {
        guard ownsVisibleBrowserTab(origin), let next = webBrowserCast.newTab(for: origin) else { return }
        openWebBrowserPanel(next)
    }

    /// - Input: existing destination and the tab whose menu was opened.
    /// - Output: updates the selected panel only when ownership and membership still match.
    /// - What: switching tabs neither starts a cast nor affects a sibling cast.
    /// - Dependencies: WebBrowserCastStore.
    @MainActor
    package func selectBrowserTab(_ destination: WebBrowserPanelConfig, from origin: WebBrowserPanelConfig) {
        guard ownsVisibleBrowserTab(origin), webBrowserCast.availableTabs(for: origin).contains(destination) else { return }
        openWebBrowserPanel(destination)
    }

    /// Hide the visible panel. The AntiBrowser tab keeps its state (login,
    /// conversation, stream) for the next web turn because the profile is
    /// persistent and the tab is not closed.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Hide the visible panel. The AntiBrowser tab keeps its state (login, conversation, stream) for the next web turn because the profile is persistent and the tab is not closed.
    /// - Dependencies: нет
    package func hideWebBrowserPanel() {
        hideWebBrowserPanel(in: NSApp?.keyWindow)
    }

    /// - Input: native window which owns the hide action (nil if unknown).
    /// - Output: hidden panel, with the live cast still running.
    /// - What: stores only weak window ownership for the next toolbar click.
    /// - Dependencies: `WebSessionState`.
    @MainActor
    private func hideWebBrowserPanel(in window: NSWindow?) {
        guard webBrowserPanelConfig != nil else { return }
        webSession.browserPanelHiddenByWindow = window
        webBrowserPanelConfig = nil
    }

    /// - Input: видимая панель, живой показ и текущие проект/чат.
    /// - Output: скрыть панель, показать прежнюю вкладку или ничего.
    /// - What: не создаёт новую вкладку и не открывает архивный аккаунт.
    /// - Dependencies: `WebBrowserCastStore`, `reusableBrowserCast`.
    @MainActor
    package var webBrowserToggleAction: WebBrowserToggleAction? {
        webBrowserToggleAction(in: NSApp?.keyWindow)
    }

    /// - Input: native window which will execute the toolbar action.
    /// - Output: scoped toolbar action or nil when reuse cannot be established.
    /// - What: rejects reopening if another window hid the cast or ownership is unknown.
    /// - Dependencies: `WebSessionState`, `reusableBrowserCast`.
    @MainActor
    package func webBrowserToggleAction(in window: NSWindow?) -> WebBrowserToggleAction? {
        if webBrowserPanelConfig != nil { return .hide }
        guard let window, webSession.browserPanelHiddenByWindow === window else { return nil }
        let current = Self.reusableBrowserCast(
            webBrowserCast.config, workspace: selectedWorkspace, session: selectedSession
        )
        return current.map { .show($0) }
    }

    /// - Input: живой показ, текущие проект и чат.
    /// - Output: прежняя конфигурация, только если это обычная вкладка именно этого чата.
    /// - What: сохраняет точный ключ вкладки; не возобновляет провайдеров из архива.
    /// - Dependencies: правила ключей обычного браузера и просмотра локального файла.
    package static func reusableBrowserCast(
        _ config: WebBrowserPanelConfig?, workspace: Workspace?, session: ChatSession?
    ) -> WebBrowserPanelConfig? {
        guard let config else { return nil }
        let projectID: String
        let chatID: String
        switch config.providerID {
        case AntiBrowserSessionProvider.id:
            projectID = workspace?.id ?? "global"
            chatID = session?.id ?? "provider-default"
        case "local-file":
            projectID = workspace?.id ?? session?.directory ?? ""
            chatID = session?.id ?? "local-file"
        default:
            // The only other historical identifiers were web model accounts.
            return nil
        }
        guard config.projectID == projectID, config.chatID == chatID else { return nil }
        return config
    }

    /// Показать миниокно браузера для текущего чата сразу, как только
    /// браузерная сессия реально заработала (owner directive 2026-12-03):
    /// картинка идёт через CHROMECAST, поэтому ждать её показа до конца
    /// вызова значит показывать пустоту.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Показать миниокно браузера для текущего чата сразу, как только браузерная сессия реально заработала (owner directive 2026-12-03): картинка идёт через CHROMECAST, поэтому ждать её показа до конца вызова значит показывать пустоту.
    /// - Dependencies: `WebBrowserCastStore`, `WebBrowserPanelConfig`
    package func presentBrowserPanelForCurrentChat() {
        if let current = Self.reusableBrowserCast(
            webBrowserCast.config, workspace: selectedWorkspace, session: selectedSession
        ) {
            openWebBrowserPanel(current)
            return
        }
        openWebBrowserPanel(WebBrowserPanelConfig(
            providerID: AntiBrowserSessionProvider.id,
            providerName: AntiBrowserSessionProvider.displayName,
            projectID: selectedWorkspace?.id ?? "global",
            chatID: selectedSession?.id ?? "provider-default"
        ))
    }

    /// Hide a visible browser panel or re-open it for the current chat.
    /// The AntiBrowser tab itself is never closed: hiding only stops showing
    /// the cast, so login and an in-flight stream survive.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Hide a visible browser panel or re-open it for the current chat. The AntiBrowser tab itself is never closed: hiding only stops showing the cast, so login and an in-flight stream survive.
    /// - Dependencies: нет
    package func toggleWebBrowserPanel() {
        toggleWebBrowserPanel(in: NSApp?.keyWindow)
    }

    /// - Input: key window at the time of the click (nil when unknown).
    /// - Output: toggled panel, or unchanged if reopening would leave its scope.
    /// - What: evaluates the browser action again at click time, not SwiftUI render time.
    /// - Dependencies: `webBrowserToggleAction(in:)`.
    @MainActor
    package func toggleWebBrowserPanel(in window: NSWindow?) {
        guard let action = webBrowserToggleAction(in: window) else { return }
        switch action {
        case .show(let config):
            openWebBrowserPanel(config)
        case .hide:
            hideWebBrowserPanel(in: window)
        }
    }

    /// User directive 2026-09-09: switching to another chat/project surfaces
    /// THAT chat's browser tab when the panel is already open; otherwise
    /// nothing changes.
    @MainActor
    /// - Input: `projectID` — String, `chatID` — String
    /// - Output: нет
    /// - What: User directive 2026-09-09: switching to another chat/project surfaces THAT chat's browser tab when the panel is already open; otherwise nothing changes.
    /// - Dependencies: `WebProviderStore.load`, `WebBrowserPanelConfig`
    package func showPanelForChatIfPooled(projectID: String, chatID: String) {
        guard let existing = webBrowserPanelConfig else { return }
        webBrowserPanelConfig = WebBrowserPanelConfig(
            providerID: existing.providerID,
            providerName: existing.providerName,
            projectID: projectID,
            chatID: chatID
        )
        webBrowserCast.activate(webBrowserPanelConfig)
    }

}
