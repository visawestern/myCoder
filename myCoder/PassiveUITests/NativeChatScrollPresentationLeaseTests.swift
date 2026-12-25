import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices

/// Only synthetic native scroll views and passive callback counters. No real
/// chat, user profile, system input, model, provider or command is involved.
@MainActor
private final class NativeScrollPresentationLeaseFixture {
    let window: NSWindow
    let scroll: NSScrollView
    let document: NSView
    let probe: NSView
    let owner = NSObject()
    let sceneID = UUID()
    let lease = UUID()
    let claim = ChatScrollBridge.shared.reservePresentationClaim()
    let mountID = UUID()
    var scrollCount = 0
    var geometryCount = 0
    var anchorCount = 0

    init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 180),
                          styleMask: [.borderless], backing: .buffered, defer: false)
        scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 260, height: 180))
        document = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 1000))
        probe = NSView(frame: .zero)
        window.isReleasedWhenClosed = false
        document.addSubview(probe)
        scroll.documentView = document
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
    }

    var callbacks: ChatScrollPresentationCallbacks { callbacks(mountID: mountID) }

    func callbacks(mountID: UUID) -> ChatScrollPresentationCallbacks {
        .init(sceneID: sceneID, owner: owner, mountID: mountID,
              anchorJumper: { [weak self] _, _ in self?.anchorCount += 1 },
              onScroll: { [weak self] _ in self?.scrollCount += 1 },
              onGeometryChange: { [weak self] in self?.geometryCount += 1 })
    }

    func attach(_ bridge: ChatScrollBridge) -> Bool {
        bridge.attachPresentation(lease: lease, claim: claim, probe: probe, scroll: scroll, callbacks: callbacks)
    }

    func detach(_ bridge: ChatScrollBridge) {
        bridge.deactivatePresentation(owner: owner, mountID: mountID)
        bridge.detachPresentation(lease: lease, probe: probe, scroll: scroll)
        window.close()
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Native scroll callback leases keep peer and superseded probe teardown separate")
    func nativeScrollPresentationCallbackOwnership() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        let a = NativeScrollPresentationLeaseFixture()
        let b = NativeScrollPresentationLeaseFixture()
        let replacement = NSView(frame: .zero)
        let lateFirstProbe = NSView(frame: .zero)
        let lateFirstClaim = bridge.reservePresentationClaim()
        let lateFirstLease = UUID()
        let replacementClaim = bridge.reservePresentationClaim()
        let replacementLease = UUID()
        let replacementMountID = UUID()
        defer {
            bridge.deactivatePresentation(owner: a.owner, mountID: replacementMountID)
            bridge.detachPresentation(lease: replacementLease, probe: replacement, scroll: a.scroll)
            bridge.detachPresentation(lease: lateFirstLease, probe: lateFirstProbe, scroll: a.scroll)
            a.detach(bridge)
            b.detach(bridge)
            bridge.detach()
        }

        try #require(a.attach(bridge))
        #expect(a.scrollCount == 0)
        bridge.activatePresentation(owner: a.owner, mountID: a.mountID)
        #expect(a.scrollCount == 1)
        let aInitial = a.scrollCount
        let epochA = bridge.bindingEpoch
        let scrollA = ObjectIdentifier(a.scroll)
        let clipA = ObjectIdentifier(a.scroll.contentView)
        #expect(bridge.isCurrentNativeBinding(epoch: epochA, scroll: scrollA, clip: clipA))

        try #require(b.attach(bridge))
        #expect(a.scrollCount == aInitial)
        #expect(b.scrollCount == 0)
        bridge.activatePresentation(owner: b.owner, mountID: b.mountID)
        #expect(b.scrollCount == 1)
        bridge.anchorJumper?("synthetic", .top)
        bridge.onGeometryChange?()
        #expect(b.anchorCount == 1)
        #expect(b.geometryCount == 1)
        #expect(a.anchorCount == 0)
        #expect(a.geometryCount == 0)
        #expect(!bridge.isCurrentNativeBinding(epoch: epochA, scroll: scrollA, clip: clipA))

        // Actual native bounds notification, then bind a peer before the
        // deferred sample's MainActor continuation resumes.
        try #require(bridge.updatePresentation(lease: a.lease, probe: a.probe,
                                               scroll: a.scroll, callbacks: a.callbacks))
        let observedA = bridge.bindingEpoch
        let clip = a.scroll.contentView
        try #require(clip.postsBoundsChangedNotifications)
        let oldOrigin = clip.bounds.origin
        // The initial clip may be at either edge in AppKit's coordinate
        // system. Move toward the real interior, not into a clamped edge.
        let targetY = oldOrigin.y >= 20 ? oldOrigin.y - 20 : oldOrigin.y + 20
        clip.scroll(to: .init(x: oldOrigin.x, y: targetY))
        a.scroll.reflectScrolledClipView(clip)
        try #require(abs(clip.bounds.origin.y - oldOrigin.y) >= 1)
        try #require(bridge.updatePresentation(lease: b.lease, probe: b.probe,
                                               scroll: b.scroll, callbacks: b.callbacks))
        let bSamples = b.scrollCount
        #expect(!bridge.isCurrentNativeBinding(epoch: observedA, scroll: scrollA, clip: clipA))
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(b.scrollCount == bSamples)
        #expect(bridge.scrollView === b.scroll)

        // Replacement of the same actual native scroll gets a new epoch,
        // even though the underlying native clip itself has not changed.
        try #require(bridge.updatePresentation(lease: a.lease, probe: a.probe,
                                               scroll: a.scroll, callbacks: a.callbacks))
        let oldAttachmentEpoch = bridge.bindingEpoch
        a.document.addSubview(replacement)
        a.document.addSubview(lateFirstProbe)
        bridge.activatePresentation(owner: a.owner, mountID: replacementMountID)
        try #require(bridge.attachPresentation(lease: replacementLease, claim: replacementClaim, probe: replacement,
                                               scroll: a.scroll, callbacks: a.callbacks(mountID: replacementMountID)))
        // Old SwiftUI reader lifecycle may finish after its same-panel successor.
        bridge.deactivatePresentation(owner: a.owner, mountID: a.mountID)
        #expect(bridge.anchorJumper != nil)
        // The older probe's first delayed claim may not replace a newer
        // live lease, even though their scene and physical native scroll match.
        #expect(!bridge.attachPresentation(lease: lateFirstLease, claim: lateFirstClaim,
                                           probe: lateFirstProbe, scroll: a.scroll, callbacks: a.callbacks))
        #expect(!bridge.isCurrentNativeBinding(epoch: oldAttachmentEpoch, scroll: scrollA, clip: clipA))
        #expect(!bridge.updatePresentation(lease: a.lease, probe: a.probe,
                                           scroll: a.scroll, callbacks: a.callbacks))
        bridge.detachPresentation(lease: a.lease, probe: a.probe, scroll: a.scroll)
        bridge.detachPresentation(lease: b.lease, probe: b.probe, scroll: b.scroll)
        bridge.detach()
        #expect(bridge.scrollView === a.scroll)
        bridge.anchorJumper?("synthetic", .top)
        #expect(a.anchorCount == 1)
        #expect(b.anchorCount == 1)
        bridge.deactivatePresentation(owner: a.owner, mountID: replacementMountID)
        #expect(bridge.anchorJumper == nil)
        bridge.detachPresentation(lease: replacementLease, probe: replacement, scroll: a.scroll)
        // The weak per-scroll high-water receipt also blocks resurrection
        // after the newer native lease leaves the same physical scroll.
        #expect(!bridge.attachPresentation(lease: lateFirstLease, claim: lateFirstClaim,
                                           probe: lateFirstProbe, scroll: a.scroll, callbacks: a.callbacks))
        #expect(bridge.scrollView == nil)
    }

    @Test("A retired real native probe's delayed attachment cannot reclaim its peer")
    func nativeScrollPresentationDelayedProbeRetirement() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        let a = NativeScrollPresentationLeaseFixture()
        let b = NativeScrollPresentationLeaseFixture()
        let oldProbe = ChatScrollProbeView()
        defer {
            oldProbe.invalidate()
            oldProbe.removeFromSuperview()
            a.detach(bridge)
            b.detach(bridge)
            bridge.detach()
        }
        oldProbe.configure(a.callbacks)
        bridge.activatePresentation(owner: a.owner, mountID: a.mountID)
        a.document.addSubview(oldProbe)
        // Both native hierarchy callbacks have queued their bounded retries;
        // invalidate while still in this actor, before any of them resume.
        oldProbe.invalidate()
        oldProbe.removeFromSuperview()
        try #require(b.attach(bridge))
        bridge.activatePresentation(owner: b.owner, mountID: b.mountID)
        let aSamples = a.scrollCount
        let bSamples = b.scrollCount
        let peerEpoch = bridge.bindingEpoch
        try await Task.sleep(nanoseconds: 260_000_000)
        #expect(bridge.scrollView === b.scroll)
        #expect(bridge.bindingEpoch == peerEpoch)
        #expect(a.scrollCount == aSamples)
        #expect(b.scrollCount == bSamples)
    }

    @Test("An older overlapping real probe's first delayed attach cannot replace the newer native lease")
    func nativeScrollPresentationLateFirstAttachDenied() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        let fixture = NativeScrollPresentationLeaseFixture()
        let oldProbe = ChatScrollProbeView()
        let replacement = NSView(frame: .zero)
        let successorLease = UUID()
        let successorMount = UUID()
        defer {
            oldProbe.invalidate()
            oldProbe.removeFromSuperview()
            bridge.deactivatePresentation(owner: fixture.owner, mountID: successorMount)
            bridge.detachPresentation(lease: successorLease, probe: replacement, scroll: fixture.scroll)
            fixture.detach(bridge)
            bridge.detach()
        }
        oldProbe.configure(fixture.callbacks)
        bridge.activatePresentation(owner: fixture.owner, mountID: fixture.mountID)
        fixture.document.addSubview(oldProbe)
        // Do not invalidate or remove the old native probe. Its first
        // hierarchy task has not run. Create a newer claim on the same scroll.
        let successorClaim = bridge.reservePresentationClaim()
        fixture.document.addSubview(replacement)
        bridge.activatePresentation(owner: fixture.owner, mountID: successorMount)
        try #require(bridge.attachPresentation(lease: successorLease, claim: successorClaim,
                                               probe: replacement, scroll: fixture.scroll,
                                               callbacks: fixture.callbacks(mountID: successorMount)))
        bridge.deactivatePresentation(owner: fixture.owner, mountID: fixture.mountID)
        let epoch = bridge.bindingEpoch
        try await Task.sleep(for: .milliseconds(260))
        #expect(bridge.scrollView === fixture.scroll)
        #expect(bridge.bindingEpoch == epoch)
        #expect(bridge.anchorJumper != nil)
        bridge.anchorJumper?("synthetic", .top)
        #expect(fixture.anchorCount == 1)
    }

    @Test("Owned background probe attaches inside a real lazy SwiftUI scroll document")
    func nativeScrollPresentationDocumentProbePlacement() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        let owner = NSObject()
        let mountID = UUID()
        var sampled = 0
        let callbacks = ChatScrollPresentationCallbacks(sceneID: UUID(), owner: owner, mountID: mountID,
            anchorJumper: { _, _ in }, onScroll: { _ in sampled += 1 }, onGeometryChange: {})
        let mount = Mount(ScrollView {
            LazyVStack {
                ForEach(0..<40, id: \.self) { index in
                    Text("Synthetic row \(index)").frame(height: 40)
                }
            }
            .background(ChatScrollProbe(presentation: callbacks).frame(width: 0, height: 0))
        })
        defer {
            bridge.deactivatePresentation(owner: owner, mountID: mountID)
            mount.close()
        }
        bridge.activatePresentation(owner: owner, mountID: mountID)
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let native = scrolls(in: mount.host).first,
               bridge.scrollView === native, sampled > 0 {
                #expect(bridge.presentationBindings.owns(native))
                return
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        Issue.record("The actual lazy document's owned background probe did not attach")
    }
}
