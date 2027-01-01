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

    /// Capture the destination before launching asynchronous navigation.
    /// A hidden tab is reusable only within its original chat and project.
    @MainActor
    /// - Input: local URL
    /// - Output: captured file and tab
    /// - What: Reuse only the owning chat and project tab.
    /// - Dependencies: ChatFileOpenLogic
    package func prepareBrowserFile(_ url: URL) -> (url: URL, config: WebBrowserPanelConfig)? {
        guard url.isFileURL, ChatFileOpenLogic.isPreviewableInBrowser(url) else { return nil }
        let config = Self.reusableBrowserCast(
            webBrowserPanelConfig ?? webBrowserCast.config,
            workspace: selectedWorkspace, session: selectedSession
        ) ?? WebBrowserPanelConfig(
            providerID: "local-file", providerName: "Local file",
            projectID: Self.localFileBrowserProjectID(workspace: selectedWorkspace, session: selectedSession),
            chatID: selectedSession?.id ?? "local-file"
        )
        openWebBrowserPanel(config)
        guard ownsVisibleBrowserTab(config) else { return nil }
        return (url, config)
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
        guard let window else { return nil }
        if let owner = webSession.browserPanelHiddenByWindow, owner !== window { return nil }
        let current = Self.reusableBrowserCast(
            webBrowserCast.config, workspace: selectedWorkspace, session: selectedSession
        )
        if let current { return .show(current) }
        guard let session = selectedSession else { return nil }
        return .show(WebBrowserPanelConfig(
            providerID: AntiBrowserSessionProvider.id,
            providerName: AntiBrowserSessionProvider.displayName,
            projectID: selectedWorkspace?.id ?? "global",
            chatID: session.id
        ))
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
            projectID = localFileBrowserProjectID(workspace: workspace, session: session)
            chatID = session?.id ?? "local-file"
        default:
            // The only other historical identifiers were web model accounts.
            return nil
        }
        guard config.projectID.utf8.elementsEqual(projectID.utf8),
              config.chatID.utf8.elementsEqual(chatID.utf8) else { return nil }
        return config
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

    /// - Input: current workspace and the owning chat, which can be standalone.
    /// - Output: the project namespace for an explicit local-file tab.
    /// - What: uses the same namespace when opening, restoring and retargeting the cast.
    /// - Dependencies: Workspace, ChatSession.
    private static func localFileBrowserProjectID(workspace: Workspace?, session: ChatSession?) -> String {
        workspace?.id ?? session?.directory ?? ""
    }

    /// - Input: selected chat and the ordinary browser's project namespace.
    /// - Output: updates the visible browser only when its owner changes.
    /// - What: uses the actual local-file scope and preserves an already owned explicit sibling.
    /// - Dependencies: selectedWorkspace, selectedSession, openWebBrowserPanel.
    @MainActor
    package func showPanelForChatIfPooled(projectID: String, chatID: String) {
        guard let existing = webBrowserPanelConfig else { return }
        let targetProject: String
        if existing.providerID == "local-file" {
            guard let session = selectedSession, session.id.utf8.elementsEqual(chatID.utf8) else { return }
            targetProject = Self.localFileBrowserProjectID(workspace: selectedWorkspace, session: session)
        } else {
            targetProject = projectID
        }
        if existing.projectID.utf8.elementsEqual(targetProject.utf8), existing.chatID.utf8.elementsEqual(chatID.utf8) {
            return
        }
        openWebBrowserPanel(WebBrowserPanelConfig(
            providerID: existing.providerID, providerName: existing.providerName,
            projectID: targetProject, chatID: chatID))
    }

}
