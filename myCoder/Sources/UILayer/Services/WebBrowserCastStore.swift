import Foundation
import CoreGraphics
import SwiftUI

/// Presentation and bridge-key rules. Selecting a tab is intentionally
/// independent from starting its capture loop.
package enum WebBrowserCastLogic {
    /// 16:9, the natural shape of a browser viewport.
    package static let thumbnailAspectRatio: CGFloat = 16.0 / 9.0

    /// - Input: panel and remembered tab in the same chat scope.
    /// - Output: tab to display, or nil if neither is known.
    /// - What: a visible selection takes precedence without starting capture.
    /// - Dependencies: WebBrowserPanelConfig.
    package static func displayConfig(
        panelConfig: WebBrowserPanelConfig?,
        castConfig: WebBrowserPanelConfig?
    ) -> WebBrowserPanelConfig? {
        panelConfig ?? castConfig
    }

    /// PiP thumbnail size for a given sidebar width.
    ///
    /// - Parameter width: thumbnail width in points.
    /// - Returns: 16:9 size.
    /// - Input: `width` — CGFloat
    /// - Output: CGSize
    /// - What: PiP thumbnail size for a given sidebar width.
    /// - Dependencies: `CGSize`
    package static func thumbnailSize(width: CGFloat) -> CGSize {
        CGSize(width: width, height: width / thumbnailAspectRatio)
    }

    /// Pause between screenshots of the cast loop.
    ///
    /// - Input: how many screenshots in a row have failed (0 after a frame).
    /// - Output: nanoseconds to sleep: ~3 FPS while frames arrive, doubling
    ///   per failure up to 3 s so a dead engine is not hammered 3 times a
    ///   second, yet a revived one is picked up within seconds.
    /// - What: back-off for the screenshot loop.
    /// - Dependencies: none.
    package static func frameDelayNanoseconds(consecutiveFailures: Int) -> UInt64 {
        let base: UInt64 = 300_000_000
        let cap: UInt64 = 3_000_000_000
        guard consecutiveFailures > 0 else { return base }
        let shift = UInt64(min(consecutiveFailures, 4))
        return min(base << shift, cap)
    }

    /// Whether a screenshot failure goes to the app log.
    ///
    /// - Input: the failure text logged last (nil = none yet / recovered),
    ///   the current failure text, and the failure streak length.
    /// - Output: true for a new kind of failure and every 100th repeat, so the
    ///   log shows why the cast is empty without one line per frame.
    /// - What: throttle for cast diagnostics.
    /// - Dependencies: none.
    package static func shouldLogFailure(lastLogged: String?,
                                         current: String,
                                         consecutiveFailures: Int) -> Bool {
        lastLogged != current || consecutiveFailures % 100 == 0
    }

    /// - Input: panel configuration, including its owner and optional tab ID.
    /// - Output: immutable cast identity, independent of label and URL.
    /// - What: namespaces selection and commands to the exact tab.
    /// - Dependencies: BrowserCastTabIdentity.
    package static func identity(for config: WebBrowserPanelConfig) -> BrowserCastTabIdentity {
        BrowserCastTabIdentity(provider: config.providerID, project: config.projectID,
                               chat: config.chatID, tab: config.tabID)
    }

    /// - Input: current panel and the owner of the outgoing request.
    /// - Output: a key scoped to that project and chat even when hidden.
    /// - What: only reuse a sibling selected by the owner.
    /// - Dependencies: AntiBrowserTabManager, AntiBrowserSessionProvider.
    package static func toolKey(current: WebBrowserPanelConfig?, projectID: String, chatID: String) -> String {
        if let current, current.projectID.utf8.elementsEqual(projectID.utf8),
           current.chatID.utf8.elementsEqual(chatID.utf8),
           current.providerID == AntiBrowserSessionProvider.id || current.providerID == "local-file" {
            return tabKey(for: current)
        }
        return AntiBrowserTabManager.makeKey(providerID: AntiBrowserSessionProvider.id,
                                             projectID: projectID, chatID: chatID)
    }

    /// - Input: original panel, exact persisted owner and optional unsaved-chat admission roots.
    /// - Output: its browser key, or nil if ownership or newly saved scope changed.
    /// - What: a newly created remote chat cannot transfer browser ownership after suspension.
    /// - Dependencies: OrdinaryStoredHistoryOwner, CapturedBrowserTabKey.
    package static func capturedToolKey(
        panel: WebBrowserPanelConfig?, owner: OrdinaryStoredHistoryOwner?, sessionID: String?,
        newChatProject: (projectID: String, contextRoot: String, toolRoot: String)? = nil
    ) -> CapturedBrowserTabKey? {
        guard let owner, let sessionID, sessionID.utf8.elementsEqual(owner.sessionID.utf8) else { return nil }
        let project = owner.storedProjectID
        let standalone = ChatSession.standaloneProjectKey
        if let newChatProject {
            guard project.utf8.elementsEqual(newChatProject.projectID.utf8) else { return nil }
            if project.utf8.elementsEqual(standalone.utf8) {
                guard newChatProject.contextRoot.isEmpty
                        || newChatProject.contextRoot.utf8.elementsEqual(standalone.utf8) else { return nil }
            } else {
                guard project.utf8.elementsEqual(newChatProject.contextRoot.utf8),
                      project.utf8.elementsEqual(newChatProject.toolRoot.utf8) else { return nil }
            }
        }
        if project.utf8.elementsEqual(standalone.utf8) {
            guard owner.storedDirectory.isEmpty || owner.storedDirectory.utf8.elementsEqual(standalone.utf8)
            else { return nil }
        } else {
            guard project.hasPrefix("/"), project != "/", project.utf8.elementsEqual(owner.storedDirectory.utf8)
            else { return nil }
        }
        if let panel, panel.projectID.utf8.elementsEqual(project.utf8),
           panel.chatID.utf8.elementsEqual(sessionID.utf8),
           panel.providerID == AntiBrowserSessionProvider.id || panel.providerID == "local-file" {
            return .init(providerID: panel.providerID, projectID: project, chatID: sessionID, tabID: panel.tabID)
        }
        return .init(providerID: AntiBrowserSessionProvider.id, projectID: project, chatID: sessionID, tabID: nil)
    }

    /// - Input: panel configuration of one tab.
    /// - Output: exact key of its browser bridge.
    /// - What: keeps existing default links compatible without merging explicit sibling tabs.
    /// - Dependencies: BrowserCastTabIdentity, AntiBrowserTabManager.
    package static func tabKey(for config: WebBrowserPanelConfig) -> String {
        identity(for: config).explicitBridgeKey ?? AntiBrowserTabManager.makeKey(
            providerID: config.providerID,
            projectID: config.projectID,
            chatID: config.chatID
        )
    }
}

/// Independent capture resources. Selection has no effect on running capture
/// loops; only explicit commands act on the exact registered tab.
@MainActor
package final class WebBrowserCastStore: ObservableObject {
    private final class Resource {
        var bridge: AntiBrowserAutomationBridge?
        var controller: ScreencastController?
        var navigationError: String?
        var navigation = BrowserCastNavigationState()
    }

    private let resolveBridge: @MainActor (String) -> AntiBrowserAutomationBridge
    private let navigateBridge: @MainActor (AntiBrowserAutomationBridge, String) async throws -> Void
    private let captureFrame: ScreencastController.CaptureFrame
    private var tabs = BrowserCastTabRegistry<Resource>()

    /// - Input: exact bridge resolver and the per-store navigation/frame transport.
    /// - Output: one independent cast store.
    /// - What: production uses the same AntiBrowser bridge; inert fixtures replace only transport, never presentation behavior.
    /// - Dependencies: AntiBrowserTabManager and ScreencastController.
    package init(
        navigateBridge: @escaping @MainActor (AntiBrowserAutomationBridge, String) async throws -> Void = {
            try await $0.navigate(to: $1)
        },
        captureFrame: @escaping ScreencastController.CaptureFrame = {
            try await $0.screenshotFrame()
        },
        resolveBridge: @escaping @MainActor (String) -> AntiBrowserAutomationBridge = {
            AntiBrowserTabManager.shared.bridge(tabKey: $0)
        }
    ) {
        self.navigateBridge = navigateBridge
        self.captureFrame = captureFrame
        self.resolveBridge = resolveBridge
    }
    @Published package private(set) var config: WebBrowserPanelConfig?
    @Published package private(set) var controller: ScreencastController?
    @Published package private(set) var bridge: AntiBrowserAutomationBridge?
    @Published package private(set) var navigationError: String?
    @Published package private(set) var isCasting = false

    @Published private var closing = Set<BrowserCastTabIdentity>()

    /// - Input: visible panel configuration.
    /// - Output: whether a close is pending.
    /// - What: guards duplicate and stale UI actions.
    /// - Dependencies: closing.
    package func isClosing(_ origin: WebBrowserPanelConfig) -> Bool {
        closing.contains(WebBrowserCastLogic.identity(for: origin))
    }

    /// - Input: selected tab at the time of the gesture.
    /// - Output: true if the closed tab was still visible on completion.
    /// - What: stops only its capture and forgets the resource after engine acknowledgement.
    /// - Dependencies: AntiBrowserTabManager, BrowserCastTabRegistry.
    package func closeTab(_ origin: WebBrowserPanelConfig) async throws -> Bool {
        let key = WebBrowserCastLogic.identity(for: origin)
        guard tabs.selected == key, let resource = tabs[key], closing.insert(key).inserted else { return false }
        defer { closing.remove(key) }
        resource.navigation.invalidate()
        setCasting(false, for: origin)
        let manager = AntiBrowserTabManager.shared
        let name = WebBrowserCastLogic.tabKey(for: origin)
        if let existing = manager.allBridges().first(where: {
            $0.key.utf8.elementsEqual(name.utf8) && $0.bridge.tabKey.utf8.elementsEqual(name.utf8)
        })?.bridge {
            try await existing.closeTab()
            if manager.allBridges().contains(where: { $0.bridge === existing }) {
                manager.release(key: name)
            }
        }
        let visible = tabs.selected == key
        tabs.remove(key)
        if visible { activate(nil) }
        return visible
    }

    package var canAddTab: Bool { tabs.canAddTab }

    /// - Input: one tab of a provider/project/chat.
    /// - Output: the implicit default and registered sibling tabs for that owner.
    /// - What: no shared window can list a different chat's registered tabs.
    /// - Dependencies: BrowserCastTabRegistry.
    package func availableTabs(for origin: WebBrowserPanelConfig) -> [WebBrowserPanelConfig] {
        let key = WebBrowserCastLogic.identity(for: origin)
        return [configuration(like: origin, tabID: nil)] + tabs.extraTabs(ownedBy: key).map {
            configuration(like: origin, tabID: $0.tab)
        }
    }

    /// - Input: selected tab initiating an explicit add.
    /// - Output: a new configuration under the same owner, if a slot is available.
    /// - What: reserves no resource until the caller actually selects this tab.
    /// - Dependencies: BrowserCastTabRegistry, UUID.
    package func newTab(for origin: WebBrowserPanelConfig) -> WebBrowserPanelConfig? {
        guard tabs.selected == WebBrowserCastLogic.identity(for: origin), canAddTab else { return nil }
        return configuration(like: origin, tabID: UUID())
    }

    /// - Input: tab to display, or nil to clear the selection.
    /// - Output: false if an extra tab cannot be registered within the cap.
    /// - What: selection does not allocate a browser bridge or start capture.
    /// - Dependencies: WebBrowserCastLogic, BrowserCastTabRegistry.
    @discardableResult
    package func activate(_ requested: WebBrowserPanelConfig?) -> Bool {
        let key = requested.map { WebBrowserCastLogic.identity(for: $0) }
        if let key, closing.contains(key) { return false }
        let resource = tabs.select(key) { Resource() }
        if requested != nil && resource == nil { return false }
        config = requested
        controller = resource?.controller
        bridge = resource?.bridge
        navigationError = resource?.navigationError
        isCasting = key.map(tabs.isCasting) ?? false
        discardIdleDefaults()
        return true
    }

    /// - Input: explicit start/stop command and the exact tab configuration.
    /// - Output: none.
    /// - What: stops the one controller, not the tab; no command creates a new tab.
    /// - Dependencies: BrowserCastTabRegistry, ScreencastController.
    package func setCasting(_ active: Bool, for requested: WebBrowserPanelConfig) {
        let key = WebBrowserCastLogic.identity(for: requested)
        guard !active || !closing.contains(key), let resource = tabs[key] else { return }
        // A manual stop must also suppress a pending auto-start when already stopped.
        resource.navigation.suppressFileCast()
        guard tabs.isCasting(key) != active else { return }
        if active, prepareBridge(for: requested, resource: resource) == nil { return }
        guard tabs.setCasting(active, tab: key) != nil else { return }
        if active {
            resource.controller?.start()
        } else {
            resource.controller?.stop()
        }
        if tabs.selected == key { isCasting = active }
        discardIdleDefaults()
    }

    /// - Input: tab configuration and existing local resource record.
    /// - Output: exact bridge used for that resource, or nil if the manager returns an alias.
    /// - What: avoid assigning another tab's bridge; the existing wire key format is unchanged.
    /// - Dependencies: resolveBridge, ScreencastController.
    private func prepareBridge(for requested: WebBrowserPanelConfig, resource: Resource) -> AntiBrowserAutomationBridge? {
        let expected = WebBrowserCastLogic.tabKey(for: requested)
        let prepared = resource.bridge ?? resolveBridge(expected)
        guard prepared.tabKey.utf8.elementsEqual(expected.utf8) else {
            let error = L.t(AppLocalizationKey.locUnavailable)
            resource.navigationError = error
            if tabs.selected == WebBrowserCastLogic.identity(for: requested) { navigationError = error }
            return nil
        }
        if resource.bridge != nil { return prepared }
        resource.navigationError = nil
        resource.bridge = prepared
        resource.controller = ScreencastController(bridge: prepared, captureFrame: captureFrame)
        if tabs.selected == WebBrowserCastLogic.identity(for: requested) {
            bridge = prepared
            controller = resource.controller
            navigationError = nil
        }
        return prepared
    }

    /// - Input: reference tab and a requested original or explicit tab ID.
    /// - Output: a sibling configuration in the same ownership scope.
    /// - What: destination labels are not part of tab identity.
    /// - Dependencies: WebBrowserPanelConfig.
    private func configuration(like origin: WebBrowserPanelConfig, tabID: UUID?) -> WebBrowserPanelConfig {
        WebBrowserPanelConfig(providerID: origin.providerID, providerName: origin.providerName,
                              projectID: origin.projectID, chatID: origin.chatID, tabID: tabID)
    }

    /// - Input: none.
    /// - Output: removes obsolete inactive default cast handles only.
    /// - What: keeps active capture, pending navigation and all capped extra
    ///   slots. Never releases an underlying browser page or shared bridge.
    /// - Dependencies: BrowserCastTabRegistry.
    private func discardIdleDefaults() {
        tabs.discardIdleDefaults { $0.navigation.currentID == nil }
    }

    /// - Input: URL, display label and capture of the originating tab.
    /// - Output: updates only that tab's most recent navigation result.
    /// - What: switching chat before the task starts cannot retarget navigation.
    /// - Dependencies: AntiBrowserAutomationBridge.navigate, AppLog, L.
    package func navigate(to url: URL, displayName: String, for requested: WebBrowserPanelConfig) async {
        let key = WebBrowserCastLogic.identity(for: requested)
        guard !closing.contains(key) else { return }
        guard let resource = tabs[key], !Task.isCancelled else { return }
        let navigationID = UUID()
        // An explicit local preview needs a frame unless already casting.
        resource.navigation.begin(navigationID, startsFileCast: url.isFileURL && !tabs.isCasting(key))
        defer {
            resource.navigation.finish(navigationID)
            discardIdleDefaults()
        }
        guard let scopedBridge = prepareBridge(for: requested, resource: resource) else { return }
        do {
            try await navigateBridge(scopedBridge, url.absoluteString)
            finishNavigation(nil, resource: resource, for: key, navigationID: navigationID)
            if !Task.isCancelled, tabs[key] === resource, resource.navigation.canStartFileCast(after: navigationID) {
                setCasting(true, for: requested)
            }
        } catch {
            guard !Task.isCancelled else { return }
            AppLog.append("cast[\(scopedBridge.tabKey)]: navigation failed: \(error.localizedDescription)")
            finishNavigation(L.t(AppLocalizationKey.locBrowserOpenFileFailed,
                                 displayName, error.localizedDescription),
                             resource: resource, for: key, navigationID: navigationID)
        }
    }

    /// - Input: result from a particular resource and its navigation attempt.
    /// - Output: updated error for that resource and, if visible, its panel.
    /// - What: ignores superseded or cancelled callbacks.
    /// - Dependencies: BrowserCastTabRegistry.
    private func finishNavigation(_ error: String?, resource: Resource,
                                  for key: BrowserCastTabIdentity, navigationID: UUID) {
        guard !Task.isCancelled, tabs[key] === resource, resource.navigation.currentID == navigationID else { return }
        resource.navigationError = error
        if tabs.selected == key { navigationError = error }
    }
}
