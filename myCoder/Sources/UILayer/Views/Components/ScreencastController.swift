import SwiftUI
import AppKit

/// Транслирует содержимое вкладки браузера в кадры для мини-каста.
/// Снимки снимаются через CDP (Page.captureScreenshot) у того же моста,
/// который обслуживает чат — то есть каст всегда показывает именно ту
/// вкладку, в которой идёт разговор.
@MainActor
package final class ScreencastController: ObservableObject {

    @Published package private(set) var frame: CGImage?
    /// CSS-размер viewport для кадра. Картинка в физических пикселях (Retina),
    /// а ввод принимается в CSS-пикселях — без этого размеры расходятся.
    @Published package private(set) var viewportSize: CGSize?
    @Published package private(set) var isActive = false

    private let bridge: AntiBrowserAutomationBridge
    private var task: Task<Void, Never>?
    private let frameIntervalNanoseconds: UInt64 = 300_000_000 // ~3 FPS

    package init(bridge: AntiBrowserAutomationBridge) {
        self.bridge = bridge
    }

    package func start() {
        guard task == nil else { return }
        isActive = true
        let bridge = bridge
        let interval = frameIntervalNanoseconds
        // `self` is looked up weakly on every frame: holding it for the whole
        // loop kept the controller (and its bridge) alive forever when the
        // view went away without `stop()`, so `deinit` never cancelled the
        // loop (audit 2026-12-11, F57).
        task = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                if let shot = try? await bridge.screenshotFrame(),
                   let image = NSImage(data: shot.data)?.cgImage(forProposedRect: nil,
                                                                context: nil,
                                                                hints: nil) {
                    guard let self else { return }
                    self.frame = image
                    self.viewportSize = shot.cssSize
                }
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    package func stop() {
        task?.cancel()
        task = nil
        isActive = false
    }

    deinit {
        task?.cancel()
    }
}
