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
        // Start the always-on cast for this tab. It is not stopped by
        // `hideWebBrowserPanel`, so the right-panel PiP keeps streaming.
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
        webBrowserPanelConfig = config
        webBrowserLastProviderID = config.providerID
        webBrowserCast.activate(config)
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
        // Only visibility changes. `webBrowserCast` keeps running: CHROMECAST
        // is always on in the browser (user directive 2026-11-13).
        webBrowserPanelConfig = nil
    }

    /// Next action of the top-bar Browser button, or nil when there is no web
    /// provider to open (the button is hidden in that case).
    ///
    /// Input: visible panel, composer provider, last shown web provider and
    /// the configured web providers. Output: `.hide`, `.show(config)` or nil.
    /// Dependencies: `WebBrowserToggleLogic` (pure rules).
    @MainActor
    package var webBrowserToggleAction: WebBrowserToggleAction? {
        WebBrowserToggleLogic.action(
            panelConfig: webBrowserPanelConfig,
            selectedProviderOptionID: selectedProviderID,
            activeProviderID: webBrowserLastProviderID,
            configs: WebProviderStore.load(defaults: defaults),
            projectID: selectedWorkspace?.id ?? selectedWorkspace?.path ?? "global",
            chatID: selectedSession?.id ?? "provider-default"
        )
    }

    /// Показать миниокно браузера для текущего чата сразу, как только
    /// браузерная сессия реально заработала (owner directive 2026-12-03):
    /// картинка идёт через CHROMECAST, поэтому ждать её показа до конца
    /// вызова значит показывать пустоту.
    @MainActor
    /// - Input: нет
    /// - Output: нет
    /// - What: Показать миниокно браузера для текущего чата сразу, как только браузерная сессия реально заработала (owner directive 2026-12-03): картинка идёт через CHROMECAST, поэтому ждать её показа до конца вызова значит показывать пустоту.
    /// - Dependencies: `WebProviderStore.load`, `WebBrowserPanelConfig`
    package func presentBrowserPanelForCurrentChat() {
        let projectID = selectedWorkspace?.id ?? selectedWorkspace?.path ?? "global"
        let chatID = selectedSession?.id ?? "provider-default"
        let providerID = webBrowserLastProviderID
            ?? WebProviderStore.load(defaults: defaults).first?.id
            ?? selectedProviderID
        guard !providerID.isEmpty else { return }
        openWebBrowserPanel(WebBrowserPanelConfig(
            providerID: providerID,
            providerName: WebProviderStore.load(defaults: defaults)
                .first(where: { $0.id == providerID })?.displayName ?? providerID,
            projectID: projectID,
            chatID: chatID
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
        guard let action = webBrowserToggleAction else { return }
        switch action {
        case .show(let config):
            openWebBrowserPanel(config)
        case .hide:
            hideWebBrowserPanel()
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
        guard let provider = WebProviderStore.load(defaults: defaults)
            .first(where: { $0.id == existing.providerID }) else { return }
        webBrowserPanelConfig = WebBrowserPanelConfig(
            providerID: provider.id,
            providerName: provider.displayName,
            projectID: projectID,
            chatID: chatID
        )
        webBrowserCast.activate(webBrowserPanelConfig)
    }

}
