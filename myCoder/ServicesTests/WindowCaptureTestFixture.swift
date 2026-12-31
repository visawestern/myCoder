import AppKit
import Testing

/// Genuine AppKit rendering without ordering a test window or changing focus.
/// A completely unordered window can still render its own view tree to pixels.
@MainActor
enum WindowCaptureTestFixture {
    private final class UnorderedWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    final class PaintedView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.systemBlue.setFill()
            bounds.fill()
            NSColor.systemYellow.setFill()
            NSRect(x: 0, y: 0, width: bounds.width / 2, height: bounds.height).fill()
        }
        override var isFlipped: Bool { false }
    }

    static func make(width: CGFloat, height: CGFloat, title: String,
                     content: NSView? = nil) throws -> NSWindow {
        _ = NSApplication.shared
        let frame = NSRect(x: -20_000, y: -20_000, width: width, height: height)
        let window = UnorderedWindow(contentRect: frame, styleMask: [.borderless],
                                     backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.title = title
        let view = content ?? PaintedView(frame: NSRect(origin: .zero, size: frame.size))
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.setFrameOrigin(frame.origin)
        do {
            try requireUnordered(window)
            view.needsDisplay = true
            view.layoutSubtreeIfNeeded()
            try requireUnordered(window)
            return window
        } catch {
            close(window)
            throw error
        }
    }

    static func requireUnordered(_ window: NSWindow) throws {
        try #require(!window.isVisible && !window.isKeyWindow && !window.isMainWindow,
                     "Capture fixture must never be ordered or focused")
        try #require(!NSScreen.screens.contains { $0.frame.intersects(window.frame) },
                     "Capture fixture must remain outside every display")
    }

    static func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    /// Decode the real PNG and compare interior pixels on the two colored halves.
    /// A blank frame, fake PNG header or same-colored capture cannot pass.
    static func requireTwoColorPNG(_ data: Data, atLeast width: Int, height: Int) throws {
        let bitmap = try #require(NSBitmapImageRep(data: data))
        try #require(bitmap.pixelsWide >= width && bitmap.pixelsHigh >= height)
        let y = bitmap.pixelsHigh / 2
        let left = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: y)?.usingColorSpace(.deviceRGB))
        let right = try #require(bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: y)?.usingColorSpace(.deviceRGB))
        let difference = abs(left.redComponent - right.redComponent)
            + abs(left.greenComponent - right.greenComponent)
            + abs(left.blueComponent - right.blueComponent)
        #expect(left.alphaComponent > 0.9 && right.alphaComponent > 0.9)
        #expect(difference > 0.2, "Painted halves must render to different pixels")
    }
}
