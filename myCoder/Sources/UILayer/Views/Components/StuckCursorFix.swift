import AppKit
import SwiftUI
import MyCoderCore

/// Kills the stuck text-insertion cursor. On macOS a visited NSTextView (chat
/// bubble, editable field) leaves the I-beam cursor active far beyond its own
/// bounds — buttons, row titles and sidebar items then show the text cursor
/// as if they were text. A local mouse-move monitor watches the cursor: when
/// it is the I-beam and the view under the pointer is not a text-editing
/// view, the arrow is restored. Hand-cursor hovers (buttons, rows) are never
/// touched — they set their own cursor explicitly.
@MainActor
package enum StuckCursorFix {
    private static var monitor: Any?
    /// Number of times the local event monitor has fired since launch. A
    /// diagnostic (GET /api/debug/cursor) to verify hover events actually
    /// reach the app (default NSWindow does NOT accept .mouseMoved events).
    private(set) static var monitoredEventCount = 0

    /// - Input: нет.
    /// - Output: нет.
    /// - What: ставит локальный монитор mouseMoved/drag один раз.
    /// - Dependencies: `monitor`, `NSEvent.addLocalMonitorForEvents`.
    package static func install() {
        guard monitor == nil else { return }
        // AppKit delivers local monitor handlers on the main thread.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            monitoredEventCount += 1
            // Capture the coordinates at event time; the async hop below must
            // not read `mouseLocationOutsideOfEventStream` (can be stale when
            // the window is not key).
            let location = event.locationInWindow
            DispatchQueue.main.async {
                StuckCursorFix.restoreArrowIfStuck(at: location)
            }
            return event
        }
    }

    /// - Input: точка или nil.
    /// - Output: нет.
    /// - What: не вмешивается в текстовые вью, иначе возвращает стрелку, если застрял I-beam.
    /// - Dependencies: `textEditingView`, `hitViewUnderPointer`, `NSCursor`.
    package static func restoreArrowIfStuck(at location: NSPoint? = nil) {
        // The default entry is the only OS cursor side effect. Autonomous
        // tests exercise the same policy through an explicitly mounted view.
        guard !TestRunDetector.isRunningTests else { return }
        replacementCursor(in: topWindowUnderPointer(), at: location, current: NSCursor.current)?.set()
    }

    /// Determines the cursor transition for the exact native window and point.
    ///
    /// - Input: explicit window, window-local point (or nil), current cursor.
    /// - Output: replacement cursor, or nil to leave it unchanged.
    /// - What: hit-tests actual AppKit views; never reads or changes the system cursor.
    /// - Dependencies: NSTextView, NSTextField, PathClickTextView, CursorHitLogic.
    package static func replacementCursor(in window: NSWindow?, at location: NSPoint?,
                                          current: NSCursor) -> NSCursor? {
        let hit = hitViewUnderPointer(in: window, at: location)
        // Text-editing surfaces (an editable/selectable NSTextView or an
        // enabled NSTextField) own the I-beam natively (zeroInsetTextView
        // cursor rects + cursorUpdate). Never fight them: just make sure the
        // I-beam is current and stop.
        // Exception: a PathClickTextView with a clickable path/link under the
        // pointer must keep its pointing-hand cursor rect — forcing the I-beam
        // here would flicker between hand and text cursor on every mouse move.
        if let editingView = textEditingView(hit: hit) {
            if let pathView = editingView as? PathClickTextView,
               let location, pathView.canShowPointingHand(at: location) {
                return nil
            }
            return current == NSCursor.iBeam ? nil : NSCursor.iBeam
        }
        guard current == NSCursor.iBeam else { return nil }
        return isActionView(hit: hit) ? NSCursor.pointingHand : NSCursor.arrow
    }

    /// True when the deepest view under the pointer is a text surface that
    /// legitimately owns the I-beam: an editable/selectable NSTextView or an
    /// enabled NSTextField.
    /// - Input: `location` — NSPoint?
    /// - Output: Bool
    /// - What: True when the deepest view under the pointer is a text surface that legitimately owns the I-beam: an editable/selectable NSTextView or an enabled NSTextField.
    /// - Dependencies: `NSPoint`
    package static func isOverTextEditingView(at location: NSPoint? = nil) -> Bool {
        textEditingViewUnderPointer(at: location) != nil
    }

    /// The deepest text-editing surface under the pointer (window-local
    /// coordinates, e.g. `event.locationInWindow`).
    /// - Input: `location` — NSPoint?
    /// - Output: NSView?
    /// - What: The deepest text-editing surface under the pointer (window-local coordinates, e.g. `event.locationInWindow`).
    /// - Dependencies: `NSPoint`, `NSView`
    package static func textEditingViewUnderPointer(at location: NSPoint?) -> NSView? {
        textEditingViewUnderPointer(in: topWindowUnderPointer(), at: location)
    }

    /// - Input: explicitly selected native window and its local pointer position.
    /// - Output: the text-editing view or nil.
    /// - What: performs the same native hit test without selecting another window.
    /// - Dependencies: hitViewUnderPointer, textEditingView.
    package static func textEditingViewUnderPointer(in window: NSWindow?, at location: NSPoint?) -> NSView? {
        textEditingView(hit: hitViewUnderPointer(in: window, at: location))
    }

    /// - Input: вью под курсором.
    /// - Output: редактируемая/выделяемая текстовая вью или nil.
    /// - What: поднимается по супервью, пока не найдёт NSTextView.
    /// - Dependencies: `NSTextView`.
    private static func textEditingView(hit: NSView?) -> NSView? {
        var current: NSView? = hit
        while let view = current {
            if let textView = view as? NSTextView, textView.isEditable || textView.isSelectable {
                return view
            }
            if let field = view as? NSTextField, field.isEnabled && field.isEditable {
                return view
            }
            current = view.superview
        }
        return nil
    }

    /// True when the pointer sits on an accessible button. SwiftUI renders
    /// plain buttons without an NSButton, but it does publish the button
    /// accessibility role — use that to show the pointing hand instead of the
    /// arrow after a text view leaves its I-beam behind.
    /// - Input: `location` — NSPoint?
    /// - Output: Bool
    /// - What: True when the pointer sits on an accessible button. SwiftUI renders plain buttons without an NSButton, but it does publish the button accessibility role — use that to show the pointing hand instead of the arrow after a text view leaves its I-beam behind.
    /// - Dependencies: `NSPoint`, `NSView`, `CursorHitLogic.isAction`
    package static func isOverActionView(at location: NSPoint? = nil) -> Bool {
        isActionView(hit: hitViewUnderPointer(in: topWindowUnderPointer(), at: location))
    }

    /// - Input: the native hit view, or nil.
    /// - Output: whether the hit view or an ancestor is an enabled native button or has an actionable role.
    /// - What: traverses only the hit view's ancestor chain; a disabled native button is not actionable.
    /// - Dependencies: NSButton, NSView accessibilityRole and CursorHitLogic.
    private static func isActionView(hit: NSView?) -> Bool {
        var current = hit
        while let view = current {
            // Native controls already expose their action state. Their AX role
            // can be unavailable or delayed; it must not determine their cursor.
            if let button = view as? NSButton { return button.isEnabled }
            let role = view.accessibilityRole()?.rawValue
            if CursorHitLogic.isAction(role: role, actionNames: []) { return true }
            current = view.superview
        }
        return false
    }

    /// - Input: exact native window and local point, or nil for the live pointer.
    /// - Output: deepest native view or nil.
    /// - What: hit-tests only that window's content rather than choosing a sibling.
    /// - Dependencies: NSView.hitTest.
    private static func hitViewUnderPointer(in window: NSWindow?, at location: NSPoint?) -> NSView? {
        guard let window, let content = window.contentView else {
            return nil
        }
        let local: NSPoint
        if let location {
            // Window-local coordinates (e.g. event.locationInWindow).
            local = location
        } else {
            local = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        }
        return content.hitTest(local)
    }

    /// - Input: нет.
    /// - Output: верхнее видимое окно или nil (headless).
    /// - What: keyWindow, mainWindow, первое видимое.
    /// - Dependencies: `NSApp`.
    private static func topWindowUnderPointer() -> NSWindow? {
        // Headless/CLI (SwiftPM-тесты): NSApp там nil — IUO уронил бы процесс
        // (GET /api/debug/cursor крашил раннер, найдено тестом 2026-11-19).
        guard let app = NSApp else { return nil }
        return app.keyWindow ?? app.mainWindow ?? app.windows.first(where: { $0.isVisible })
    }
}

/// Read-only diagnostics for cursor verification (endpoint `GET /api/debug/cursor`).
/// Reports the exact current cursor identity, the mouse position, and — for the
/// window that contains the mouse — the view chain under the pointer with text-ness
/// flags. Lets an external driver (cliclick + curl) verify real cursor behavior in
/// the running app instead of guessing from screenshots.
@MainActor
package enum CursorDiagnostics {
    /// - Input: нет.
    /// - Output: диагностика курсора: позиция, экран, имя курсора.
    /// - What: собирает данные для debug-эндпоинта.
    /// - Dependencies: `NSEvent.mouseLocation`, `NSScreen.main`, `topWindowUnderPointer`.
    package static func snapshot() -> [String: Any] {
        let mouse = NSEvent.mouseLocation
        let mainScreenHeight = NSScreen.main?.frame.height ?? 0

        var cursorName = "unknown"
        let cursor = NSCursor.current
        if cursor === NSCursor.iBeam { cursorName = "iBeam" }
        else if cursor === NSCursor.arrow { cursorName = "arrow" }
        else if cursor === NSCursor.pointingHand { cursorName = "pointingHand" }
        else if cursor === NSCursor.crosshair { cursorName = "crosshair" }
        else { cursorName = String(describing: cursor) }

        var windows: [[String: Any]] = []
        var targetWindow: [String: Any] = [:]
        // Headless/CLI (SwiftPM-тесты): NSApp там nil — пустой снапшот вместо краша.
        for window in (NSApp?.windows ?? []) where window.isVisible {
            let local = window.convertPoint(fromScreen: mouse)
            var entry: [String: Any] = [
                "title": window.title,
                "frame": [
                    "x": window.frame.origin.x,
                    "y": window.frame.origin.y,
                    "width": window.frame.width,
                    "height": window.frame.height
                ],
                "containsMouse": window.frame.contains(mouse),
                "localPoint": ["x": local.x, "y": local.y]
            ]
            if let content = window.contentView {
                entry["textViews"] = textViews(in: content, window: window)
            }
            if window.frame.contains(mouse), let content = window.contentView {
                let hit = content.hitTest(local)
                var chain: [[String: Any]] = []
                var textUnderPointer = false
                var current: NSView? = hit
                while let view = current {
                    var info: [String: Any] = ["class": String(describing: type(of: view))]
                    if let textView = view as? NSTextView {
                        info["isEditable"] = textView.isEditable
                        info["isSelectable"] = textView.isSelectable
                        info["isFieldEditor"] = textView.isFieldEditor
                        if textView.isEditable || textView.isSelectable { textUnderPointer = true }
                    }
                    if let field = view as? NSTextField {
                        info["isEnabled"] = field.isEnabled
                        info["isEditable"] = field.isEditable
                        if field.isEnabled && field.isEditable { textUnderPointer = true }
                    }
                    chain.append(info)
                    current = view.superview
                }
                entry["hitChain"] = chain
                entry["textUnderPointer"] = textUnderPointer
                targetWindow = entry
            }
            windows.append(entry)
        }

        return [
            "cursor": cursorName,
            "monitorFires": StuckCursorFix.monitoredEventCount,
            "cursorUpdateFired": ZeroInsetTextView.cursorUpdateFired,
            "mouseScreenBottomLeft": ["x": mouse.x, "y": mouse.y],
            "mainScreenHeight": mainScreenHeight,
            "windows": windows,
            "targetWindow": targetWindow
        ]
    }

    /// Recursively collect every text-editing surface (NSTextView subclass /
    /// NSTextField) in the hierarchy with its frame in window coordinates.
    /// - Input: `view` — NSView, `window` — NSWindow
    /// - Output: [[String: Any]]
    /// - What: Recursively collect every text-editing surface (NSTextView subclass / NSTextField) in the hierarchy with its frame in window coordinates.
    /// - Dependencies: `NSView`, `NSWindow`, `NSTextView`, `NSTextField`
    private static func textViews(in view: NSView, window: NSWindow) -> [[String: Any]] {
        var result: [[String: Any]] = []
        if let textView = view as? NSTextView {
            let frameInWindow = view.convert(view.bounds, to: nil)
            result.append([
                "class": String(describing: type(of: view)),
                "frameInWindow": ["x": frameInWindow.origin.x, "y": frameInWindow.origin.y,
                                  "width": frameInWindow.width, "height": frameInWindow.height],
                "isEditable": textView.isEditable,
                "isSelectable": textView.isSelectable
            ])
        } else if let field = view as? NSTextField {
            let frameInWindow = view.convert(view.bounds, to: nil)
            result.append([
                "class": "NSTextField",
                "frameInWindow": ["x": frameInWindow.origin.x, "y": frameInWindow.origin.y,
                                  "width": frameInWindow.width, "height": frameInWindow.height],
                "isEditable": field.isEditable,
                "isEnabled": field.isEnabled
            ])
        }
        for subview in view.subviews {
            result.append(contentsOf: textViews(in: subview, window: window))
        }
        return result
    }
}
