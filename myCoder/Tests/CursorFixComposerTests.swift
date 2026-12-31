import XCTest
import AppKit
import SwiftUI
@testable import myCoder

/// Глобальный монитор `StuckCursorFix` сбрасывает I-beam в стрелку, только
/// если под указателем НЕ текстовая редактируемая поверхность. Эти тесты
/// фиксируют, что поле ввода сообщения (ZeroInsetTextView) распознаётся как
/// текстовая поверхность (регрессия: стрелочка при наведении на композер,
/// репорт 2026-10-30).
@MainActor
final class CursorFixComposerTests: XCTestCase {

    private final class UnorderedWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private func makeWindow() -> NSWindow {
        _ = NSApplication.shared
        let frame = NSRect(x: -20_000, y: -20_000, width: 400, height: 100)
        let window = UnorderedWindow(contentRect: frame, styleMask: [.borderless],
                                     backing: .buffered, defer: false)
        // Swift owns these fixtures. AppKit's legacy close-time release would
        // race ARC and leave a transform animation retaining a closed window.
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.setFrameOrigin(frame.origin)
        assertUnordered(window)
        return window
    }

    private func assertUnordered(_ window: NSWindow) {
        XCTAssertFalse(window.isVisible || window.isKeyWindow || window.isMainWindow)
        XCTAssertFalse(NSScreen.screens.contains { $0.frame.intersects(window.frame) })
    }

    private func closeWindow(_ window: NSWindow) {
        assertUnordered(window)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    func testWindowFixtureUsesExplicitLifetimeWithoutAnimations() {
        let window = makeWindow()
        defer {
            // Keep this red-step regression test safe even before the helper
            // adopts the explicit ownership contract.
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        XCTAssertFalse(window.isReleasedWhenClosed, "ARC owns the fixture; close must not release it a second time")
        XCTAssertEqual(window.animationBehavior, .none, "Fixture windows must not leave transform animations on the next test's run loop")
        assertUnordered(window)
    }

    private func makeComposerTextView(in window: NSWindow) -> ZeroInsetTextView {
        let textView = ZeroInsetTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        textView.isEditable = true
        textView.isSelectable = true
        window.contentView = textView
        textView.layoutSubtreeIfNeeded()
        assertUnordered(window)
        return textView
    }

    func testComposerIsTextEditingAndPlainBackgroundIsNot() {
        let window = makeWindow()
        defer { closeWindow(window) }

        // A genuine mounted NSTextView, not a synthetic role or cursor state.
        let textView = makeComposerTextView(in: window)
        let center = NSPoint(x: 200, y: 50)
        XCTAssertNotNil(window.contentView?.hitTest(center))
        XCTAssertTrue(StuckCursorFix.textEditingViewUnderPointer(in: window, at: center) === textView)
        XCTAssertTrue(textView.isEditable)
        XCTAssertTrue(textView.isSelectable)
        // Explicit nil never resolves the real mounted composer by ambient focus.
        XCTAssertNil(StuckCursorFix.textEditingViewUnderPointer(in: nil, at: center))

        // The same point in the same window, with a real non-text view.
        let background = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        window.contentView = background
        XCTAssertNil(StuckCursorFix.textEditingViewUnderPointer(in: window, at: center))
    }

    func testMonitorEnsuresIBeamOverTextSurface() {
        let window = makeWindow()
        defer { closeWindow(window) }
        _ = makeComposerTextView(in: window)
        let center = NSPoint(x: 200, y: 50)
        // Exercise the actual monitor's decision with an explicit cursor value.
        // Neither NSCursor.current nor .set() is used by this fixture.
        XCTAssertEqual(StuckCursorFix.replacementCursor(in: window, at: center, current: .arrow), NSCursor.iBeam)
        XCTAssertNil(StuckCursorFix.replacementCursor(in: window, at: center, current: .iBeam))
    }

    func testMonitorLeavesArrowOverPlainBackground() {
        let window = makeWindow()
        defer { closeWindow(window) }
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        let center = NSPoint(x: 200, y: 50)
        XCTAssertNil(StuckCursorFix.replacementCursor(in: window, at: center, current: .arrow))
        // Regression: the previously stuck I-beam must actually be restored.
        XCTAssertEqual(StuckCursorFix.replacementCursor(in: window, at: center, current: .iBeam), NSCursor.arrow)
        XCTAssertNil(StuckCursorFix.replacementCursor(in: window, at: center, current: .pointingHand))
    }

    @objc private func fixtureAction(_ sender: NSButton) {
        XCTFail("A cursor decision must not invoke the mounted button's action")
    }

    private func hitBelongsToButton(_ background: NSView, point: NSPoint, button: NSButton) -> Bool {
        var hit = background.hitTest(point)
        while let view = hit {
            if view === button { return true }
            hit = view.superview
        }
        return false
    }

    func testMonitorRestoresPointingHandOverNativeAction() {
        let window = makeWindow()
        defer { closeWindow(window) }
        let background = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        window.contentView = background
        let button = NSButton(title: "Fixture action", target: self, action: #selector(fixtureAction(_:)))
        button.frame = NSRect(x: 130, y: 25, width: 140, height: 50)
        button.isEnabled = true
        background.addSubview(button)
        background.layoutSubtreeIfNeeded()
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        XCTAssertTrue(button.window === window)
        XCTAssertTrue(hitBelongsToButton(background, point: center, button: button),
                      "Native hit must be the actual button or its descendant")
        XCTAssertEqual(StuckCursorFix.replacementCursor(in: window, at: center, current: .iBeam), NSCursor.pointingHand)
        XCTAssertNil(StuckCursorFix.replacementCursor(in: window, at: center, current: .pointingHand))

        button.isEnabled = false
        XCTAssertTrue(hitBelongsToButton(background, point: center, button: button),
                      "Disabled control must still exercise its native cursor policy")
        XCTAssertEqual(StuckCursorFix.replacementCursor(in: window, at: center, current: .iBeam), NSCursor.arrow)
        let blank = NSPoint(x: 30, y: 50)
        XCTAssertTrue(background.hitTest(blank) === background)
        XCTAssertEqual(StuckCursorFix.replacementCursor(in: window, at: blank, current: .iBeam), NSCursor.arrow)
        assertUnordered(window)
    }
}
