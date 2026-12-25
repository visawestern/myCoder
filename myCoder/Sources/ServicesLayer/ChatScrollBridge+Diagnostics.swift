import AppKit
import Foundation

/// Existing process diagnostics and window-scan fallback, kept separate from
/// the exact native passive attachment ownership of the scroll bridge.
extension ChatScrollBridge {
    /// Diagnostic: what view is under the pointer (or under a given screen
    /// point)? Used to find who intercepts scroll-wheel events.
    /// - Input: точка экрана или nil (берётся курсор).
    /// - Output: диагностическая цепочка вью под точкой.
    /// - What: обходит hit-test цепочку и описывает её.
    /// - Dependencies: `NSApp`, `NSEvent.mouseLocation`.
    package func hitChain(atScreenPoint screenPoint: NSPoint? = nil) -> [String: Any] {
        guard passiveSceneID == nil else { return ["error": "passive presentation"] }
        let point = screenPoint ?? NSEvent.mouseLocation
        // Headless/CLI-контекст (SwiftPM-тесты): `NSApp` там nil, и обращение
        // к IUO роняло бы процесс фатально — API отвечает ошибкой вместо краша.
        guard let app = NSApp,
              let window = app.keyWindow
                ?? app.mainWindow
                ?? app.windows.first(where: { $0.isVisible }),
              let content = window.contentView else {
            return ["error": "no window"]
        }
        let windowPoint = window.convertPoint(fromScreen: point)
        let local = content.convert(windowPoint, from: nil)
        let hit = content.hitTest(local)
        var chain: [String] = []
        var textUnderPointer = false
        var current: NSView? = hit
        while let view = current {
            chain.append(String(describing: type(of: view)))
            if let textView = view as? NSTextView,
               (textView.isEditable || textView.isSelectable) {
                textUnderPointer = true
            }
            current = view.superview
        }
        return [
            "screen": ["x": Double(point.x), "y": Double(point.y)],
            "local": ["x": Double(local.x), "y": Double(local.y)],
            "hit": hit.map { String(describing: type(of: $0)) } ?? "nil",
            "textUnderPointer": textUnderPointer,
            "chain": chain
        ]
    }

    // MARK: - Window fallback

    /// When no probe has attached (e.g. the lazy stack has not materialized
    /// the bottom sentinel yet), find the most likely chat scroll view by
    /// scanning the key window's view tree. The chat scroll view is the
    /// largest visible vertical scroll container. This keeps the API usable
    /// in every scroll position — the probe remains the preferred source.
    /// - Input: нет.
    /// - Output: кандидаты-скроллы ключевого окна с площадью и высотой.
    /// - What: обходит дерево вью и собирает вертикальные скроллы.
    /// - Dependencies: `NSApp`, `walk`.
    package func windowScrollViews() -> [(view: NSScrollView, area: CGFloat, documentHeight: CGFloat, frame: CGRect)] {
        guard passiveSceneID == nil else { return [] }
        // Headless/CLI-контекст (SwiftPM-тесты): `NSApp` там nil, и обращение
        // к IUO роняло бы процесс фатально — API отвечает ошибкой вместо краша.
        guard let app = NSApp,
              let window = app.keyWindow
                ?? app.mainWindow
                ?? app.windows.first(where: { $0.isVisible }) else {
            return []
        }
        var found: [NSScrollView] = []
        /// - Input: вью.
        /// - Output: нет.
        /// - What: рекурсивно добавляет NSScrollView в found.
        /// - Dependencies: `found`.
        func walk(_ view: NSView) {
            if let scrollView = view as? NSScrollView {
                found.append(scrollView)
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        if let contentView = window.contentView {
            walk(contentView)
        }
        return found.compactMap { scrollView in
            guard let document = scrollView.documentView else { return nil }
            let viewport = scrollView.contentView.bounds.height
            let documentHeight = document.frame.height
            guard viewport > 50, documentHeight > viewport + 1 else { return nil }
            let frame = scrollView.frame
            let area = frame.width * viewport
            return (scrollView, area, documentHeight, frame)
        }
        .sorted { $0.area > $1.area }
    }

    /// - Input: нет.
    /// - Output: лучший chat scroll view или nil.
    /// - What: предпочитает привязанный широкий, иначе самый крупный из окна.
    /// - Dependencies: `windowScrollViews`.
    package func resolvedScrollView() -> NSScrollView? {
        if passiveSceneID != nil { return passiveBoundScrollView }
        let candidates = windowScrollViews()
        let wide = candidates.first(where: { $0.frame.width >= 400 })
        if let current = scrollView, current.window != nil {
            // If a wider chat scroll view exists and we are bound to a narrow
            // sidebar (or any smaller candidate), rebind to the chat view.
            if let wide, current !== wide.view {
                bind(wide.view)
                monitoringSource = "window-scan"
                return wide.view
            }
            let stillValid = candidates.contains { $0.view === current }
            if stillValid {
                return current
            }
        }
        if let wide {
            return wide.view
        }
        return candidates.first?.view
    }

    /// Ensure the sample recorder is attached to the resolved scroll view. The
    /// probe is preferred; when it has not attached (e.g. the lazy stack has
    /// not materialized), bind the window-scanned candidate so wheel
    /// reproductions record offset samples too.
    /// - Input: нет.
    /// - Output: нет.
    /// - What: биндит window-скан кандидат, если probe не привязался, и помечает источник.
    /// - Dependencies: `resolvedScrollView`, `bind`, `monitoringSource`.
    package func ensureMonitoring() {
        guard passiveSceneID == nil, scrollView == nil else { return }
        guard let resolved = resolvedScrollView() else { return }
        bind(resolved)
        monitoringSource = "window-scan"
        lastCommand = [
            "ok": true,
            "source": "monitor",
            "note": "bound via window-scan (probe did not attach)",
            "documentHeight": Double(snapshot(for: resolved).documentHeight)
        ]
    }

}
