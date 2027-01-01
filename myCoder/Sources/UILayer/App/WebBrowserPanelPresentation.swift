import Foundation
import Observation
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// The visible panel and its independently retained live cast share this
/// presentation owner. Selecting/restoring a panel is never a navigation
/// request or a file-chooser operation.
@MainActor @Observable
package final class WebBrowserPanelPresentation {
    @ObservationIgnored package let cast: WebBrowserCastStore
    package private(set) var visibleConfig: WebBrowserPanelConfig?
    package private(set) var lastProviderID: String?
    @ObservationIgnored private weak var hiddenByWindow: AnyObject?

    package init(cast: WebBrowserCastStore) {
        self.cast = cast
    }

    package convenience init() {
        self.init(cast: WebBrowserCastStore())
    }

    /// - Input: exact selected configuration.
    /// - Output: whether the existing cast store admitted it.
    /// - What: opens only a presentation; never navigates or allocates a bridge.
    /// - Dependencies: WebBrowserCastStore.
    @discardableResult
    package func open(_ config: WebBrowserPanelConfig) -> Bool {
        guard cast.activate(config) else { return false }
        visibleConfig = config
        lastProviderID = config.providerID
        hiddenByWindow = nil
        return true
    }

    /// - Input: explicit file URL and current project/chat scope.
    /// - Output: original URL and existing owned sibling or new passive default tab.
    /// - What: capture one destination without opening a chooser or contacting the browser.
    /// - Dependencies: ChatFileOpenLogic, reusable, open.
    package func prepareFile(_ url: URL, workspace: Workspace?, session: ChatSession?)
        -> (url: URL, config: WebBrowserPanelConfig)? {
        guard url.isFileURL, ChatFileOpenLogic.isPreviewableInBrowser(url) else { return nil }
        let config = Self.reusable(visibleConfig ?? cast.config, workspace: workspace, session: session)
            ?? WebBrowserPanelConfig(providerID: "local-file", providerName: "Local file",
                projectID: Self.localFileProjectID(workspace: workspace, session: session),
                chatID: session?.id ?? "local-file")
        guard open(config), ownsVisible(config, workspace: workspace, session: session) else { return nil }
        return (url, config)
    }

    /// - Input: captured panel configuration and current project/chat.
    /// - Output: whether the exact active presentation is still owned.
    /// - What: prevent delayed tab controls from changing another chat.
    /// - Dependencies: reusable.
    package func ownsVisible(_ config: WebBrowserPanelConfig, workspace: Workspace?, session: ChatSession?) -> Bool {
        visibleConfig == config && cast.config == config
            && Self.reusable(config, workspace: workspace, session: session) == config
    }

    /// - Input: optional original window, or nil when closing without a known window.
    /// - Output: only the visible presentation is hidden.
    /// - What: the actual bridge/controller, frame and capture loop remain untouched.
    /// - Dependencies: visibleConfig.
    package func hide(in window: AnyObject?) {
        guard visibleConfig != nil else { return }
        hiddenByWindow = window
        visibleConfig = nil
    }

    /// - Input: original window of a reopening gesture.
    /// - Output: whether a hidden cast may be restored in that window.
    /// - What: another live hiding window cannot be borrowed; closing it does not disable manual reopening forever.
    /// - Dependencies: hiddenByWindow.
    private func allowsRestore(in window: AnyObject?) -> Bool {
        guard let window else { return false }
        if let owner = hiddenByWindow { return owner === window }
        return true
    }

    /// - Input: captured thumbnail, original window and current project/chat.
    /// - Output: exact existing tab reopened, or no mutation.
    /// - What: a delayed thumbnail cannot replace a different visible/remembered cast.
    /// - Dependencies: reusable, allowsRestore, open.
    @discardableResult
    package func restoreThumbnail(_ origin: WebBrowserPanelConfig, in window: AnyObject?,
                                   workspace: Workspace?, session: ChatSession?) -> Bool {
        guard cast.config == origin, Self.reusable(origin, workspace: workspace, session: session) == origin
        else { return false }
        if let visibleConfig { return visibleConfig == origin }
        guard allowsRestore(in: window) else { return false }
        return open(origin)
    }

    /// - Input: original window and current chat.
    /// - Output: hide, restore the exact cast, open a passive ordinary tab, or no action.
    /// - What: the same-file restore never falls through to a chooser or default selection.
    /// - Dependencies: reusable, allowsRestore, AntiBrowserSessionProvider.
    package func toggleAction(in window: AnyObject?, workspace: Workspace?, session: ChatSession?) -> WebBrowserToggleAction? {
        if visibleConfig != nil { return .hide }
        guard allowsRestore(in: window) else { return nil }
        if let current = Self.reusable(cast.config, workspace: workspace, session: session) { return .show(current) }
        guard let session else { return nil }
        return .show(WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id,
            providerName: AntiBrowserSessionProvider.displayName, projectID: workspace?.id ?? "global",
            chatID: session.id))
    }

    /// - Input: original window and current chat.
    /// - Output: applies only the currently admitted action.
    /// - What: showing an existing cast never repeats the navigation that opened its file.
    /// - Dependencies: toggleAction, open, hide.
    package func toggle(in window: AnyObject?, workspace: Workspace?, session: ChatSession?) {
        guard let action = toggleAction(in: window, workspace: workspace, session: session) else { return }
        switch action {
        case .show(let config): open(config)
        case .hide: hide(in: window)
        }
    }

    /// - Input: live config, current exact project/chat.
    /// - Output: same ordinary/local-file tab, never an archived provider or foreign owner.
    /// - What: preserve the explicit tab UUID and exact UTF-8 scope.
    /// - Dependencies: AntiBrowserSessionProvider, localFileProjectID.
    package static func reusable(_ config: WebBrowserPanelConfig?, workspace: Workspace?, session: ChatSession?)
        -> WebBrowserPanelConfig? {
        guard let config else { return nil }
        let projectID: String
        let chatID: String
        switch config.providerID {
        case AntiBrowserSessionProvider.id:
            projectID = workspace?.id ?? "global"
            chatID = session?.id ?? "provider-default"
        case "local-file":
            projectID = localFileProjectID(workspace: workspace, session: session)
            chatID = session?.id ?? "local-file"
        default: return nil
        }
        guard config.projectID.utf8.elementsEqual(projectID.utf8),
              config.chatID.utf8.elementsEqual(chatID.utf8) else { return nil }
        return config
    }

    /// - Input: selected workspace and owning chat (possibly standalone).
    /// - Output: matching local-file project namespace.
    /// - What: keep opening, restoration and retargeting consistent.
    /// - Dependencies: Workspace, ChatSession.
    package static func localFileProjectID(workspace: Workspace?, session: ChatSession?) -> String {
        workspace?.id ?? session?.directory ?? ""
    }
}
