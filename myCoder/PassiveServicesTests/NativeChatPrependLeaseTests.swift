import AppKit
import Foundation
import Testing
@testable import MyCoderServices

/// Two non-ordered synthetic native windows only: actual bridge identity,
/// original height compensation, and exact scoped retirement.
@MainActor
@Suite("Native legacy prepend ownership", .serialized)
struct NativeChatPrependLeaseTests {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    /// A private native geometry witness; it can never become the user's active window.
    private final class OffscreenWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private final class Mount {
        let window: NSWindow
        let scroll: NSScrollView
        let document: Document

        init(offset: CGFloat) throws {
            let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
            let offscreen = frame.offsetBy(dx: -20_000, dy: -20_000)
            let screens = NSScreen.screens
            try #require(!screens.isEmpty && screens.allSatisfy { !$0.frame.intersects(offscreen) })
            window = OffscreenWindow(contentRect: offscreen,
                                     styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.setFrameOrigin(offscreen.origin)
            scroll = NSScrollView(frame: frame)
            document = Document(frame: NSRect(x: 0, y: 0, width: 300, height: 1_000))
            scroll.documentView = document
            window.contentView = scroll
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                             && !window.isVisible && !window.isKeyWindow && !window.isMainWindow)
            } catch {
                close()
                throw error
            }
        }

        var offset: CGFloat { scroll.contentView.bounds.origin.y }
        func close() { window.contentView = nil; window.close() }
    }

    @Test("Foreign rebind discards old compensation; stale completion cannot retire the new owner")
    func exactTwoWindowLease() throws {
        _ = NSApplication.shared
        let bridge = ChatScrollBridge.workspace()
        bridge.detach()
        defer { bridge.detach() }
        let first = try Mount(offset: 100)
        defer { first.close() }
        let second = try Mount(offset: 200)
        defer { second.close() }
        bridge.attach(from: first.document)
        let aMapping = try #require(ChatScrollPrependMapping(scrollView: first.scroll))
        let bMapping = try #require(ChatScrollPrependMapping(scrollView: second.scroll))
        #expect(aMapping.window != nil && bMapping.window != nil && aMapping != bMapping)
        let now = Date()
        let aFrame = CGRect(x: 0, y: first.offset, width: 200, height: 80)
        let a = try #require(bridge.armPrependAnchorOwned(rowFrames: ["same-row": aFrame],
                                                         expectedMapping: aMapping, now: now))
        #expect(bridge.ownsLegacyPrepend(a))
        bridge.attach(from: second.document)
        #expect(!bridge.ownsLegacyPrepend(a) && bridge.prependAnchor == nil)
        let originalB = second.offset
        first.document.setFrameSize(NSSize(width: 300, height: 1_300))
        #expect(!bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification))
        #expect(abs(second.offset - originalB) < 0.5)
        let foreign = bridge.armPrependAnchorOwned(expectedMapping: aMapping)
        #expect(foreign == nil)
        let bFrame = CGRect(x: 0, y: originalB, width: 200, height: 80)
        let b = try #require(bridge.armPrependAnchorOwned(rowFrames: ["same-row": bFrame],
                                                         expectedMapping: bMapping, now: now))
        let staleFinish = bridge.finishPrependIfOwned(a)
        #expect(!staleFinish && bridge.ownsLegacyPrepend(b))
        second.document.setFrameSize(NSSize(width: 300, height: 1_300))
        _ = bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification)
        #expect(abs(second.offset - (originalB + 300)) < 0.5)
        // A stale preference has the same row ID but belongs to the old window.
        let staleFrames = ["same-row": CGRect(x: 0, y: 850, width: 200, height: 80)]
        let beforeCorrection = second.offset
        let unscoped = bridge.correctPrependRow(frames: staleFrames, now: now)
        let wrongLease = bridge.correctPrependRowOwned(frames: staleFrames, lease: a, now: now)
        #expect(!unscoped && !wrongLease && second.offset == beforeCorrection)
        let currentFrames = ["same-row": CGRect(x: 0, y: originalB + 320, width: 200, height: 80)]
        let current = bridge.correctPrependRowOwned(frames: currentFrames, lease: b, now: now)
        #expect(current && abs(second.offset - (originalB + 320)) < 0.5)
        let finished = bridge.finishPrependIfOwned(b)
        #expect(finished && bridge.prependAnchor == nil && !bridge.ownsLegacyPrepend(b))
        let settled = second.offset
        second.document.setFrameSize(NSSize(width: 300, height: 1_400))
        #expect(!bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification))
        #expect(abs(second.offset - settled) < 0.5)
    }

    @Test("Document replacement under the same scroll view invalidates its exact old lease")
    func sameScrollerNewDocument() throws {
        _ = NSApplication.shared
        let bridge = ChatScrollBridge.workspace()
        bridge.detach()
        let mount = try Mount(offset: 100)
        defer { bridge.detach(); mount.close() }
        // Two separate actual native probe views in the same scroll hierarchy.
        // Exercise the bridge callback directly; no delayed SwiftUI task or focus.
        let probeA1 = NSView(frame: .zero), probeA2 = NSView(frame: .zero)
        mount.document.addSubview(probeA1)
        mount.document.addSubview(probeA2)
        bridge.attach(from: probeA1)
        let oldMapping = try #require(ChatScrollPrependMapping(scrollView: mount.scroll))
        let first = try #require(bridge.armPrependAnchorOwned(expectedMapping: oldMapping))
        bridge.attach(from: probeA2)
        #expect(bridge.ownsLegacyPrepend(first)) // unchanged physical hierarchy
        let old = try #require(bridge.armPrependAnchorOwned(expectedMapping: oldMapping))
        #expect(old.token != first.token)
        let staleSameMapping = bridge.finishPrependIfOwned(first)
        #expect(!staleSameMapping && bridge.ownsLegacyPrepend(old))
        let replacement = Document(frame: NSRect(x: 0, y: 0, width: 300, height: 1_000))
        mount.scroll.documentView = replacement
        bridge.attach(from: replacement)
        #expect(!bridge.ownsLegacyPrepend(old) && bridge.prependAnchor == nil)
        let newMapping = try #require(ChatScrollPrependMapping(scrollView: mount.scroll))
        #expect(newMapping.scroll == oldMapping.scroll && newMapping.document != oldMapping.document)
        let new = try #require(bridge.armPrependAnchorOwned(expectedMapping: newMapping))
        let staleFinish = bridge.finishPrependIfOwned(old)
        #expect(!staleFinish && bridge.ownsLegacyPrepend(new))
        bridge.detach()
        #expect(!bridge.ownsLegacyPrepend(new) && bridge.prependAnchor == nil)
    }

    @Test("Unmounted stock fallback preserves the existing height compensation")
    func unmountedStockFallback() throws {
        _ = NSApplication.shared
        let bridge = ChatScrollBridge.workspace()
        bridge.detach()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 300, height: 1_000))
        scroll.documentView = document
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 100))
        bridge.attach(from: document)
        defer { bridge.detach() }
        let mapping = try #require(ChatScrollPrependMapping(scrollView: scroll))
        #expect(mapping.window == nil)
        let owned = bridge.armPrependAnchorOwned(expectedMapping: mapping)
        #expect(owned == nil)
        bridge.armPrependAnchor()
        #expect(bridge.prependAnchor != nil)
        document.setFrameSize(NSSize(width: 300, height: 1_300))
        _ = bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification)
        #expect(abs(scroll.contentView.bounds.origin.y - 400) < 0.5)
    }
}
