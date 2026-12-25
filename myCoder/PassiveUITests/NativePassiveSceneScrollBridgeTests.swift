import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices

/// A synthetic, flipped native document with real clip geometry, no live
/// account, API command, global input, or application window focus.
@MainActor
private final class PassiveLocalSceneScrollDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class PassiveLocalSceneScrollWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class PassiveLocalSceneScrollFixture {
    let sceneID: UUID
    let owner = NSObject()
    let mountID = UUID()
    let lease = UUID()
    let bridge: ChatScrollBridge
    let window: NSWindow
    let scroll: NSScrollView
    let document: PassiveLocalSceneScrollDocument
    let probe: NSView
    let tracking = ChatScrollTracking()
    var sampleCount = 0
    var geometryCount = 0
    var pinCount = 0
    var followEnabled = false

    init(windowX: CGFloat) {
        let id = UUID()
        sceneID = id
        bridge = ChatScrollBridge.makePassivePresentationBridge(sceneID: id)
        window = PassiveLocalSceneScrollWindow(contentRect: NSRect(x: windowX, y: -20_000, width: 280, height: 180),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 280, height: 180))
        document = PassiveLocalSceneScrollDocument(frame: NSRect(x: 0, y: 0, width: 280, height: 1000))
        probe = NSView(frame: .zero)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        document.addSubview(probe)
        scroll.documentView = document
        window.contentView = scroll
        window.setFrameOrigin(.init(x: windowX, y: -20_000))
        window.orderBack(nil)
        scroll.layoutSubtreeIfNeeded()
    }

    var callbacks: ChatScrollPresentationCallbacks {
        .init(sceneID: sceneID, owner: owner, mountID: mountID,
              anchorJumper: { _, _ in },
              onScroll: { [weak self] _ in self?.sampleCount += 1 },
              onGeometryChange: { [weak self] in self?.observedGeometry() })
    }

    func attach() -> Bool {
        let claim = bridge.reservePresentationClaim()
        guard bridge.attachPresentation(lease: lease, claim: claim, probe: probe,
                                        scroll: scroll, callbacks: callbacks) else { return false }
        bridge.activatePresentation(owner: owner, mountID: mountID)
        return true
    }

    func rememberBottom() {
        bridge.pinToBottom()
        tracking.rememberLiveTail(bridge.currentSnapshot(), backingScale: bridge.scrollBackingScale)
    }

    func observedGeometry() {
        geometryCount += 1
        guard followEnabled else { return }
        tracking.followLiveTailIfAllowed(bridge.currentSnapshot(),
                                         wasFollowing: true, backingScale: bridge.scrollBackingScale) {
            pinCount += 1
            bridge.pinToBottom()
            return bridge.currentSnapshot()
        }
    }

    func grow(_ height: CGFloat) {
        document.setFrameSize(.init(width: document.frame.width, height: document.frame.height + height))
        scroll.layoutSubtreeIfNeeded()
    }

    func close() {
        bridge.deactivatePresentation(owner: owner, mountID: mountID)
        bridge.detachPresentation(lease: lease, probe: probe, scroll: scroll)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Two private scene bridges own native geometry and input independently; physical-pixel guard remains local")
    func nativePrivateSceneScrollBridgeIsolation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let a = PassiveLocalSceneScrollFixture(windowX: -20_000)
        let b = PassiveLocalSceneScrollFixture(windowX: -19_600)
        defer { a.close(); b.close() }
        #expect(a.bridge !== b.bridge)
        #expect(a.bridge !== ChatScrollBridge.shared)
        #expect(b.bridge !== ChatScrollBridge.shared)
        #expect(a.bridge.currentSnapshot().viewportHeight == 0)
        #expect(a.bridge.resolvedScrollView() == nil)
        #expect(a.bridge.windowScrollViews().isEmpty)
        #expect(a.bridge.snapshot(for: b.scroll).viewportHeight == 0)
        a.bridge.attach(from: b.probe)
        #expect(a.bridge.resolvedScrollView() == nil)
        let foreignClaim = a.bridge.reservePresentationClaim()
        #expect(!a.bridge.attachPresentation(lease: UUID(), claim: foreignClaim, probe: b.probe,
                                             scroll: b.scroll, callbacks: b.callbacks))
        try #require(a.attach())
        try #require(b.attach())
        #expect(a.bridge.resolvedScrollView() === a.scroll)
        #expect(b.bridge.resolvedScrollView() === b.scroll)
        #expect(a.bridge.snapshot(for: b.scroll).viewportHeight == 0)

        a.bridge.setOffset(40)
        b.bridge.setOffset(90)
        #expect(abs(a.bridge.currentSnapshot().offsetY - 40) < 0.1)
        #expect(abs(b.bridge.currentSnapshot().offsetY - 90) < 0.1)
        // Actual same-process native live-scroll notifications are registered
        // on different scroll objects. No event is posted to the OS.
        let bInput = b.bridge.userScrollInputVersion
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: a.scroll)
        #expect(a.bridge.isUserScrolling())
        #expect(!b.bridge.isUserScrolling())
        #expect(b.bridge.userScrollInputVersion == bInput)
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: a.scroll)
        a.bridge.lastUserScrollAt = nil
        #expect(!a.bridge.isUserScrolling())

        // A windowless event is deliberately ambiguous; it must not mark
        // either private bridge or infer ownership from the global pointer.
        let nilWindow = try #require(NSEvent.otherEvent(with: .applicationDefined, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0))
        #expect(nilWindow.window == nil)
        let aInput = a.bridge.userScrollInputVersion
        a.bridge.noteWheelEvent(nilWindow)
        b.bridge.noteWheelEvent(nilWindow)
        #expect(a.bridge.userScrollInputVersion == aInput)
        #expect(b.bridge.userScrollInputVersion == bInput)
        #expect(a.bridge.lastUserScrollAt == nil)
        #expect(b.bridge.lastUserScrollAt == nil)
        let foreignEvent = try #require(NSEvent.otherEvent(with: .applicationDefined, location: .init(x: 10, y: 10),
            modifierFlags: [], timestamp: 0, windowNumber: b.window.windowNumber, context: nil,
            subtype: 0, data1: 0, data2: 0))
        try #require(foreignEvent.window === b.window)
        let aWheel = a.bridge.wheelEventsObserved
        a.bridge.noteWheelEvent(foreignEvent)
        #expect(a.bridge.userScrollInputVersion == aInput)
        #expect(a.bridge.wheelEventsObserved == aWheel)
        #expect(a.bridge.lastUserScrollAt == nil)

        a.rememberBottom()
        b.rememberBottom()
        let aBottom = a.bridge.currentSnapshot()
        let bBottom = b.bridge.currentSnapshot()
        let pixel = 1 / a.bridge.scrollBackingScale
        try #require(aBottom.maxOffsetY > pixel)
        a.bridge.setOffset(aBottom.maxOffsetY - pixel)
        let reading = a.bridge.currentSnapshot()
        try #require(abs(reading.offsetY - aBottom.maxOffsetY + pixel) < 0.1)
        #expect(!ChatScrollLogic.isAtPhysicalBottom(offsetY: reading.offsetY,
                                                   maxOffsetY: reading.maxOffsetY,
                                                   backingScale: a.bridge.scrollBackingScale))

        // The real native document frame observers now exercise the same
        // ChatScrollTracking physical-pixel guard as the ordinary feed.
        a.followEnabled = true
        b.followEnabled = true
        let aGeometryBefore = a.geometryCount
        let bGeometryBefore = b.geometryCount
        a.grow(80)
        b.grow(80)
        try await Task.sleep(for: .milliseconds(30))
        #expect(a.geometryCount > aGeometryBefore)
        #expect(b.geometryCount > bGeometryBefore)
        #expect(a.pinCount == 0)
        #expect(abs(a.bridge.currentSnapshot().offsetY - reading.offsetY) < 0.1)
        #expect(b.pinCount > 0)
        let newB = b.bridge.currentSnapshot()
        #expect(newB.maxOffsetY > bBottom.maxOffsetY)
        #expect(ChatScrollLogic.isAtPhysicalBottom(offsetY: newB.offsetY,
                                                  maxOffsetY: newB.maxOffsetY,
                                                  backingScale: b.bridge.scrollBackingScale))

        // The old scroller is still an actual native window object, but no
        // current presenting probe owns it. Local work must not use it or B.
        let oldA = a.scroll.contentView.bounds.origin.y
        let oldB = b.scroll.contentView.bounds.origin.y
        a.probe.removeFromSuperview()
        #expect(a.bridge.currentSnapshot().viewportHeight == 0)
        #expect(a.bridge.resolvedScrollView() == nil)
        a.bridge.setOffset(10)
        a.bridge.pinToBottom()
        a.bridge.noteUserScrollIntent()
        #expect(a.bridge.lastUserScrollAt == nil)
        #expect(a.scroll.contentView.bounds.origin.y == oldA)
        #expect(b.scroll.contentView.bounds.origin.y == oldB)
    }

    @Test("A newer private scene native claim cannot be displaced by an old different physical reader")
    func nativePrivateSceneScrollBridgeLocalClaimHighWater() throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let old = PassiveLocalSceneScrollFixture(windowX: -20_000)
        let next = PassiveLocalSceneScrollFixture(windowX: -19_600)
        defer { old.close(); next.close() }
        let bridge = old.bridge
        let firstClaim = bridge.reservePresentationClaim()
        let firstLease = UUID()
        let nextClaim = bridge.reservePresentationClaim()
        let nextLease = UUID()
        let nextMount = UUID()
        let nextCallbacks = ChatScrollPresentationCallbacks(sceneID: old.sceneID, owner: old.owner,
            mountID: nextMount, anchorJumper: { _, _ in }, onScroll: { _ in }, onGeometryChange: {})
        defer {
            bridge.deactivatePresentation(owner: old.owner, mountID: nextMount)
            bridge.detachPresentation(lease: nextLease, probe: next.probe, scroll: next.scroll)
            bridge.detachPresentation(lease: firstLease, probe: old.probe, scroll: old.scroll)
        }
        try #require(bridge.attachPresentation(lease: firstLease, claim: firstClaim, probe: old.probe,
                                               scroll: old.scroll, callbacks: old.callbacks))
        bridge.activatePresentation(owner: old.owner, mountID: old.mountID)
        try #require(bridge.attachPresentation(lease: nextLease, claim: nextClaim, probe: next.probe,
                                               scroll: next.scroll, callbacks: nextCallbacks))
        bridge.activatePresentation(owner: old.owner, mountID: nextMount)
        #expect(!bridge.updatePresentation(lease: firstLease, probe: old.probe,
                                           scroll: old.scroll, callbacks: old.callbacks))
        #expect(!bridge.attachPresentation(lease: firstLease, claim: firstClaim, probe: old.probe,
                                           scroll: old.scroll, callbacks: old.callbacks))
        bridge.detachPresentation(lease: firstLease, probe: old.probe, scroll: old.scroll)
        #expect(bridge.resolvedScrollView() === next.scroll)
        bridge.detachPresentation(lease: nextLease, probe: next.probe, scroll: next.scroll)
        #expect(bridge.resolvedScrollView() == nil)
        #expect(!bridge.attachPresentation(lease: firstLease, claim: firstClaim, probe: old.probe,
                                           scroll: old.scroll, callbacks: old.callbacks))
        #expect(bridge.resolvedScrollView() == nil)
    }
}
