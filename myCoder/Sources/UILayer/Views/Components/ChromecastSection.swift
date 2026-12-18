import SwiftUI

/// Right-sidebar CHROMECAST section: a collapsible spoiler with a live
/// picture-in-picture thumbnail of the built-in browser.
///
/// The screenshot loop is owned by `WebBrowserCastStore` and is NOT stopped
/// when this spoiler is closed or when the chat browser panel is hidden, so
/// the picture stays live and re-opening the spoiler is instant.
///
/// Input: the visible browser panel (if any) and the always-on cast tab.
/// Output: a collapsed header, or a 16:9 live thumbnail that opens the browser.
/// Dependencies: `WebBrowserCastLogic` for tab/PiP rules.
package struct ChromecastSection: View {
    @EnvironmentObject package var appState: AppState
    /// Свёрнутость секции и клик по её заголовку (общая с остальными
    /// секциями панели, состояние — на чат).
    package let spoiler: RightPanelSpoilerBinding

    private var config: WebBrowserPanelConfig? {
        WebBrowserCastLogic.displayConfig(
            panelConfig: appState.webBrowserPanelConfig,
            castConfig: appState.webBrowserCast.config
        )
    }

    package var body: some View {
        if let config {
            VStack(alignment: .leading, spacing: 8) {
                header(config)
                RightPanelSpoilerBody(isCollapsed: spoiler.isCollapsed(.chromecast)) {
                    ChromecastThumbnail(store: appState.webBrowserCast,
                                        config: config) {
                        appState.openWebBrowserPanel(config)
                    }
                }
            }
            .padding(RightPanelLayout.sectionInset)
            .task(id: config) {
                // Safety net: the store normally starts the cast when the web
                // turn begins, but the section must never show a dead image.
                appState.webBrowserCast.activate(config)
            }
        }
    }

    /// Заголовок-спойлер: клик скрывает или показывает живую картинку.
    ///
    /// - Parameter config: вкладка, которая транслируется сейчас (её имя
    ///   показывается рядом с названием секции).
    /// - Returns: строка заголовка с шевроном и названием провайдера.
    /// - Input: `config` — WebBrowserPanelConfig
    /// - Output: some View
    /// - What: Заголовок-спойлер: клик скрывает или показывает живую картинку.
    /// - Dependencies: `WebBrowserPanelConfig`, `View`, `RightPanelSpoilerHeader`, `AppLocalizationKey.locChromecast`, `Color.mimo`, `Text`
    private func header(_ config: WebBrowserPanelConfig) -> some View {
        RightPanelSpoilerHeader(
            section: .chromecast,
            title: L.t(AppLocalizationKey.locChromecast),
            icon: "dot.radiowaves.left.and.right",
            tint: Color.mimo.cyan,
            isCollapsed: spoiler.isCollapsed(.chromecast),
            titleSize: 12,
            onToggle: { spoiler.toggle(.chromecast) }
        ) {
            Text(config.providerName)
                .interfaceFont(size: 10)
                .foregroundColor(Color.mimo.textMuted)
                .lineLimit(1)
        }
    }
}

/// The PiP image itself. Observing only the store keeps 3 FPS frame updates
/// from re-rendering the whole right panel; the frames themselves reach the
/// picture through `ObservedBrowserCastView`. Rendering `BrowserCastView`
/// directly here left the PiP black forever: nothing observed the
/// controller's `frame`, so the representable never got a new image
/// (owner report 2026-12-15).
private struct ChromecastThumbnail: View {
    @ObservedObject package var store: WebBrowserCastStore
    package let config: WebBrowserPanelConfig
    package let onOpen: () -> Void

    private var size: CGSize {
        WebBrowserCastLogic.thumbnailSize(width: 220)
    }

    package var body: some View {
        Button(action: onOpen) {
            ZStack {
                if store.config == config,
                   let screencast = store.controller,
                   let bridge = store.bridge {
                    ObservedBrowserCastView(screencast: screencast, bridge: bridge,
                                            navigationError: store.navigationError,
                                            compact: true)
                        // The thumbnail is a preview, not a second input
                        // surface: a click opens the real browser panel.
                        .allowsHitTesting(false)
                } else {
                    placeholder
                }
            }
            .frame(width: size.width, height: size.height)
            .background(Color.black.opacity(0.85))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.mimo.cyan.opacity(0.55), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.3), radius: 6, x: 0, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(HandCursorButtonStyle())
        .help(L.t(AppLocalizationKey.locBrowserShow))
    }

    private var placeholder: some View {
        VStack(spacing: 6) {
            Image(systemName: "globe")
                .interfaceFont(size: 18)
                .foregroundColor(Color.mimo.cyan.opacity(0.7))
            ProgressView()
                .scaleEffect(0.6)
        }
    }
}
