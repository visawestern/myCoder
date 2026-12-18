import Foundation
import CoreGraphics
import SwiftUI

/// Pure rules for the always-on browser cast (CHROMECAST).
///
/// The cast is not tied to panel visibility: once a tab is known it keeps
/// streaming, so the right-panel PiP thumbnail stays live even while the chat
/// panel is hidden. These helpers decide which tab is displayed, when the
/// screenshot loop must move to another tab, and the PiP geometry.
///
/// Dependencies: CoreGraphics for CGFloat and the tab-key builder. No UI
/// state, no networking — fully testable.
package enum WebBrowserCastLogic {
    /// 16:9, the natural shape of a browser viewport.
    package static let thumbnailAspectRatio: CGFloat = 16.0 / 9.0

    /// The tab the CHROMECAST thumbnail should show.
    ///
    /// The visible panel wins (the user is looking at that tab). With the
    /// panel hidden, the last cast tab remains — this is what keeps the PiP
    /// alive after "hide browser".
    ///
    /// - Parameters:
    ///   - panelConfig: visible browser panel, nil when hidden.
    ///   - castConfig: tab the running screencast belongs to.
    /// - Returns: the tab to display, or nil when nothing was ever cast.
    /// - Input: `panelConfig` — WebBrowserPanelConfig?, `castConfig` — WebBrowserPanelConfig?
    /// - Output: WebBrowserPanelConfig?
    /// - What: The tab the CHROMECAST thumbnail should show.
    /// - Dependencies: `WebBrowserPanelConfig`
    package static func displayConfig(
        panelConfig: WebBrowserPanelConfig?,
        castConfig: WebBrowserPanelConfig?
    ) -> WebBrowserPanelConfig? {
        panelConfig ?? castConfig
    }

    /// Whether the screenshot loop should be running.
    ///
    /// - Parameter castConfig: tab the screencast belongs to.
    /// - Returns: true whenever a tab is known, even if the panel is hidden.
    /// - Input: `castConfig` — WebBrowserPanelConfig?
    /// - Output: Bool
    /// - What: Whether the screenshot loop should be running.
    /// - Dependencies: `WebBrowserPanelConfig`
    package static func shouldCast(castConfig: WebBrowserPanelConfig?) -> Bool {
        castConfig != nil
    }

    /// Whether the store must replace its screencast controller.
    ///
    /// - Parameters:
    ///   - current: tab of the running controller.
    ///   - requested: tab the caller wants now (nil = stop).
    /// - Returns: true when the controller must be stopped/recreated.
    /// - Input: `current` — WebBrowserPanelConfig?, `requested` — WebBrowserPanelConfig?
    /// - Output: Bool
    /// - What: Whether the store must replace its screencast controller.
    /// - Dependencies: `WebBrowserPanelConfig`
    package static func needsNewController(
        current: WebBrowserPanelConfig?,
        requested: WebBrowserPanelConfig?
    ) -> Bool {
        current != requested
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

    /// AntiBrowser tab key of a panel config.
    ///
    /// - Parameter config: provider/project/chat identity.
    /// - Returns: the same key the chat bridge uses.
    /// - Input: `config` — WebBrowserPanelConfig
    /// - Output: String
    /// - What: AntiBrowser tab key of a panel config.
    /// - Dependencies: `WebBrowserPanelConfig`, `AntiBrowserTabManager.makeKey`
    package static func tabKey(for config: WebBrowserPanelConfig) -> String {
        AntiBrowserTabManager.makeKey(
            providerID: config.providerID,
            projectID: config.projectID,
            chatID: config.chatID
        )
    }
}

/// Owns the ONE always-on screencast of the active browser tab.
///
/// Both the chat's browser panel and the right-sidebar CHROMECAST thumbnail
/// render this controller, so a tab is never polled twice. Hiding the panel
/// does not stop the loop: only switching to another tab (or app teardown)
/// replaces it.
@MainActor
package final class WebBrowserCastStore: ObservableObject {
    /// Tab the running screencast belongs to.
    @Published package private(set) var config: WebBrowserPanelConfig?
    /// Live frame source shared by every cast view.
    @Published package private(set) var controller: ScreencastController?
    /// Input bridge of the same tab (used by the interactive chat panel).
    @Published package private(set) var bridge: AntiBrowserAutomationBridge?
    /// Why the last navigation of this tab failed (for example, opening a
    /// local file); nil after a successful navigation or a tab switch. Before
    /// this the failure was swallowed and the cast just stayed empty.
    @Published package private(set) var navigationError: String?

    /// Point the always-on cast at `requested`, reusing the controller when
    /// the tab did not change.
    ///
    /// - Input: `requested` — tab to cast; nil stops the loop.
    /// - Output: none; publishes the new tab, controller and bridge.
    /// - What: replaces the screenshot loop only when the tab changes.
    /// - Dependencies: `WebBrowserCastLogic`, `AntiBrowserTabManager`.
    package func activate(_ requested: WebBrowserPanelConfig?) {
        guard WebBrowserCastLogic.needsNewController(current: config, requested: requested) else {
            return
        }
        controller?.stop()
        config = requested
        navigationError = nil
        guard let requested else {
            controller = nil
            bridge = nil
            return
        }
        let tabBridge = AntiBrowserTabManager.shared.bridge(
            tabKey: WebBrowserCastLogic.tabKey(for: requested)
        )
        let next = ScreencastController(bridge: tabBridge)
        next.start()
        bridge = tabBridge
        controller = next
    }

    /// Navigates the cast tab and keeps the outcome visible.
    ///
    /// - Input: `url` — page to open in the tab of `config`.
    /// - Output: none; on failure `navigationError` holds a readable reason
    ///   and the app log gets a line, on success it is cleared.
    /// - What: the one navigation path of the cast (the "Open in Internal
    ///   Browser" menu): navigating the SAME tab the cast shows, so the key
    ///   always equals `WebBrowserCastLogic.tabKey(for:)`.
    /// - Dependencies: `AntiBrowserAutomationBridge.navigate`, `AppLog`, `L`.
    package func navigate(to url: URL, displayName: String) async {
        guard let bridge else { return }
        let tab = config
        do {
            try await bridge.navigate(to: url.absoluteString)
            if config == tab { navigationError = nil }
        } catch {
            AppLog.append("cast[\(bridge.tabKey)]: navigation to \(url.absoluteString) failed: \(error.localizedDescription)")
            guard config == tab else { return }
            navigationError = L.t(AppLocalizationKey.locBrowserOpenFileFailed,
                                  displayName, error.localizedDescription)
        }
    }
}
