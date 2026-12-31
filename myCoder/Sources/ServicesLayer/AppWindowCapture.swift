import AppKit
import Foundation

import MyCoderCore
import MyCoderStorage
/// Screenshot of the app's own window, captured from inside the process.
///
/// This is the AppKit analogue of a browser's `captureVisibleTab()`: no Screen
/// Recording permission for the window server, no `screencapture` subprocess,
/// just the window's own view tree rendered into a bitmap. Three strategies are
/// tried in order because layer-backed SwiftUI content behaves differently
/// from plain AppKit views:
///
/// 1. `cacheDisplay(in:to:)` — exact for AppKit controls and text.
/// 2. `CALayer.render(in:)` — covers SwiftUI's layer tree.
/// 3. `dataWithPDF(inside:)` — last resort for views that only draw in PDF.
///
/// The chosen strategy is reported so a blank screenshot is never passed off as
/// success without a trace.
@MainActor
package enum AppWindowCapture {
    package struct Shot {
        package let pngData: Data
        package let width: Int
        package let height: Int
        package let method: String
        package let windowTitle: String
        package let pointSize: CGSize

        package init(pngData: Data, width: Int, height: Int, method: String, windowTitle: String, pointSize: CGSize) {
            self.pngData = pngData
            self.width = width
            self.height = height
            self.method = method
            self.windowTitle = windowTitle
            self.pointSize = pointSize
        }
    }

    /// Находит окно приложения для снимка.
    ///
    /// - Input: нет.
    /// - Output: `keyWindow`, иначе `mainWindow`, иначе первое видимое окно с контентом; nil если окна нет.
    /// - What: в headless-контексте (тесты, `NSApp == nil`) возвращает nil, а не падает.
    /// - Dependencies: `NSApp`.
    package static func frontWindow() -> NSWindow? {
        // Headless/CLI-контекст (SwiftPM-тесты, утилиты без NSApplication):
        // `NSApp` там nil, и обращение к IUO роняло бы процесс фатально —
        // API `/api/screenshot` обязан вернуть ошибку, а не упасть.
        guard let app = NSApp else { return nil }
        return app.keyWindow
            ?? app.mainWindow
            ?? app.windows.first(where: { $0.isVisible && $0.contentView != nil })
    }

    /// DI-швы для headless-тестов. Дефолт nil сохраняет реальный AppKit-путь.
    package static var captureProvider: (() -> Shot?)?
    package static var writeHandler: ((Shot, URL) throws -> Void)?
    package static var defaultURLProvider: (() -> URL)?

    /// Captures the app window or a test-provided shot.
    ///
    /// - Input: optional window (production) or injected provider (tests).
    /// - Output: a `Shot` with PNG bytes and the chosen render method.
    /// - What: delegates to the injected provider first, otherwise renders
    ///   the real view tree through cacheDisplay/layerRender/pdf.
    /// - Dependencies: AppKit view tree; no subprocess, no screen recording.
    package static func capture(window: NSWindow? = nil, includeFrame: Bool = false) -> Shot? {
        guard AppWindowEffectScope.allowsLiveWindows else { return nil }
        if let captureProvider { return captureProvider() }
        return captureResolvedWindow(window ?? frontWindow(), includeFrame: includeFrame)
    }

    /// Renders only the supplied window. A nil target cannot fall back to a
    /// sibling window and no synthetic capture provider can substitute its pixels.
    ///
    /// - Input: explicitly resolved window and optional native frame inclusion.
    /// - Output: a real PNG shot, or nil when the target is absent or blank.
    /// - What: runs the same native render pipeline as the default capture entry.
    /// - Dependencies: AppKit view tree and the scoped live-window policy.
    package static func captureResolvedWindow(_ window: NSWindow?, includeFrame: Bool = false) -> Shot? {
        guard AppWindowEffectScope.allowsLiveWindows else { return nil }
        // `includeFrame`: рамка окна (superview контента) — со строкой
        // заголовка, toolbar и вкладками; по умолчанию только контент.
        guard let window,
              let content = window.contentView,
              case let view = includeFrame ? (content.superview ?? content) : content,
              view.bounds.width > 1,
              view.bounds.height > 1 else {
            return nil
        }

        if let rep = cacheDisplay(view: view),
           let shot = png(from: rep, method: "cacheDisplay", window: window) {
            return shot
        }
        if let rep = layerRender(view: view, scale: window.backingScaleFactor),
           let shot = png(from: rep, method: "layerRender", window: window) {
            return shot
        }
        if let rep = pdfRender(view: view),
           let shot = png(from: rep, method: "pdf", window: window) {
            return shot
        }
        return nil
    }

    /// Writes a captured shot to disk (or through the injected test handler).
    ///
    /// - Input: shot and destination URL.
    /// - Output: none; throws on I/O failure.
    /// - What: creates parent directories and atomically writes PNG bytes.
    /// - Dependencies: `FileManager` (production default).
    package static func write(_ shot: Shot, to url: URL) throws {
        if let writeHandler {
            try writeHandler(shot, url)
            return
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try shot.pngData.write(to: url, options: .atomic)
    }

    /// Default screenshot destination (or injected URL in tests).
    ///
    /// - Input: none.
    /// - Output: absolute file URL under the temporary directory.
    /// - What: uses the injected provider when present, otherwise a
    ///   timestamped `mycoder-window-*.png` path.
    /// - Dependencies: `Date`, `FileManager` (production default).
    package static func defaultURL() -> URL {
        if let defaultURLProvider { return defaultURLProvider() }
        let stamp = ISO8601DateFormatter()
            .string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        return FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-window-\(stamp).png")
    }

    // MARK: - Renderers

    /// Рендерит вид стратегией `cacheDisplay`.
    ///
    /// - Input: `view` — корневой вид окна.
    /// - Output: bitmap или nil, если рендер пуст.
    /// - What: точна для AppKit-контролов и текста; плоский/пустой результат считается неудачей.
    /// - Dependencies: `isBlank`.
    private static func cacheDisplay(view: NSView) -> NSBitmapImageRep? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard !isBlank(rep) else { return nil }
        return rep
    }

    /// Рендерит дерево слоёв вида через `CALayer.render`.
    ///
    /// - Input: `view` — вид; `scale` — масштаб экрана (не меньше 1).
    /// - Output: bitmap или nil при отсутствии слоя, нулевом размере или пустом результате.
    /// - What: создаёт CGContext, переворачивает ось Y (AppKit снизу вверх) и рендерит слой; покрывает SwiftUI.
    /// - Dependencies: `CGContext`, `isBlank`.
    private static func layerRender(view: NSView, scale: CGFloat) -> NSBitmapImageRep? {
        guard let layer = view.layer else { return nil }
        let factor = max(1, scale)
        let width = Int((view.bounds.width * factor).rounded(.up))
        let height = Int((view.bounds.height * factor).rounded(.up))
        guard width > 1, height > 1,
              let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }

        // AppKit's coordinate system is bottom-left; the bitmap must be
        // top-left, so flip vertically before rendering the layer tree.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: factor, y: -factor)
        layer.render(in: context)

        guard let image = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = view.bounds.size
        guard !isBlank(rep) else { return nil }
        return rep
    }

    /// Рендерит вид через PDF как последнее средство.
    ///
    /// - Input: `view` — вид.
    /// - Output: bitmap или nil.
    /// - What: `dataWithPDF` → `NSImage` → TIFF → bitmap; пустой результат отбрасывается.
    /// - Dependencies: `isBlank`.
    private static func pdfRender(view: NSView) -> NSBitmapImageRep? {
        let data = view.dataWithPDF(inside: view.bounds)
        guard !data.isEmpty,
              let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        guard !isBlank(rep) else { return nil }
        return rep
    }

    /// Кодирует bitmap в PNG и собирает `Shot`.
    ///
    /// - Input: `rep` — bitmap; `method` — имя стратегии; `window` — окно (для заголовка).
    /// - Output: `Shot` с PNG, размерами в пикселях и точках или nil при ошибке кодирования.
    /// - What: пишет в `Shot` выбранный метод, чтобы пустой снимок нельзя было выдать за успех.
    /// - Dependencies: `NSBitmapImageRep`.
    private static func png(
        from rep: NSBitmapImageRep,
        method: String,
        window: NSWindow
    ) -> Shot? {
        guard let data = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        return Shot(
            pngData: data,
            width: rep.pixelsWide,
            height: rep.pixelsHigh,
            method: method,
            windowTitle: window.title,
            pointSize: rep.size
        )
    }

    /// A single flat colour (or full transparency) means the strategy rendered
    /// nothing — report that as a failure so the caller can try the next one.
    /// - Input: `rep` — NSBitmapImageRep
    /// - Output: Bool
    /// - What: A single flat colour (or full transparency) means the strategy rendered nothing — report that as a failure so the caller can try the next one.
    /// - Dependencies: `NSBitmapImageRep`, `UInt32`
    private static func isBlank(_ rep: NSBitmapImageRep) -> Bool {
        guard rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return true }
        let stepX = max(1, rep.pixelsWide / 24)
        let stepY = max(1, rep.pixelsHigh / 24)
        var colors: Set<UInt32> = []
        var visible = 0
        var y = 0
        while y < rep.pixelsHigh {
            var x = 0
            while x < rep.pixelsWide {
                if let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) {
                    let alpha = UInt32((color.alphaComponent * 255).rounded())
                    if alpha > 8 {
                        visible += 1
                        let rgba = (UInt32((color.redComponent * 255).rounded()) << 24)
                            | (UInt32((color.greenComponent * 255).rounded()) << 16)
                            | (UInt32((color.blueComponent * 255).rounded()) << 8)
                            | alpha
                        colors.insert(rgba)
                    }
                }
                x += stepX
            }
            y += stepY
        }
        if visible == 0 { return true }
        return colors.count <= 1
    }
}
