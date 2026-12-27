import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Automatic native fixture stays offscreen and never acquires focus.
/// It proves real local geometry/epoch changes and hidden-window denial,
/// not per-row desktop visibility authority or live idle release.
@MainActor
@Suite("Native passive lazy viewport accounting", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveLazyViewportAccountingTests {
    @MainActor
    private final class Fixture {
        let ids = (0..<60).map { "lazy-viewport-\($0)" }
        let ledger = PassiveChatRemountLedger()
        let registry = PassiveLazyRowRegistry()
        let scope: PassiveChatRemountLedger.Scope
        let stamp: PassiveLazyPrependStamp

        init() {
            let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture-lazy-viewport", displayGeneration: UUID())
            scope = .init(sceneID: owner.windowID, chatID: owner.chatID, projectRoot: "/fixture")!
            stamp = .init(owner: owner, projectRoot: scope.projectRoot, hydrationVisitID: UUID(),
                          sourceRevision: UUID(), revision: UUID())
            registry.enter(stamp: stamp)
        }
    }

    @MainActor
    private final class WakeProbe {
        struct Event {
            let lease: PassiveChatRemountLedger.Lease?
            let epoch: UInt64
        }
        private(set) var events: [Event] = []

        func record(_ ledger: PassiveChatRemountLedger) {
            events.append(.init(lease: ledger.activeLease, epoch: ledger.lazyViewportEpoch))
        }
    }

    @MainActor
    private struct Content: View {
        let fixture: Fixture
        let probe: WakeProbe?
        @State private var viewportHeight: CGFloat = 240

        init(fixture: Fixture, probe: WakeProbe? = nil) {
            self.fixture = fixture
            self.probe = probe
        }

        private var callback: (() -> Void)? {
            guard let probe else { return nil }
            return { probe.record(fixture.ledger) }
        }

        var body: some View {
            ScrollView {
                ChatFeedStackLayout.make(usesEagerStack: false, viewportHeight: viewportHeight,
                    loadingIndicator: { EmptyView() }, rows: {
                        ForEach(fixture.ids, id: \.self) { id in
                            Text(id).frame(width: 200, height: 32)
                                .id(id)
                                .background {
                                    PassiveLazyRowMarker(registry: fixture.registry, stamp: fixture.stamp, rowID: id)
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                        }
                    })
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.scope,
                        onViewportTransition: callback)
                        .allowsHitTesting(false).accessibilityHidden(true))
            }
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight))
        }
    }

    @Test("Actual offscreen lazy clip movement changes its epoch; hidden rows never grant idle visibility")
    func nativeLazyViewportEpoch() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let (lease, first) = try await settled(fixture, mount: mount)
        #expect(!NSScreen.screens.contains { $0.frame.intersects(mount.window.frame) })
        #expect(!first.sample.isWindowVisibleOnScreen && first.sample.isScrollable && first.sample.isAtPhysicalBottom)
        #expect(fixture.registry.visibleAnchor(stamp: fixture.stamp, ledger: fixture.ledger) != nil)
        #expect(fixture.registry.observedViewportReceipt(stamp: fixture.stamp,
            presentedIDs: fixture.ids, ledger: fixture.ledger) == nil)
        let markerGap = PassiveLazyRowRegistry()
        markerGap.enter(stamp: fixture.stamp)
        switch markerGap.idleViewportRead(stamp: fixture.stamp, presentedIDs: fixture.ids, ledger: fixture.ledger) {
        case .invalid: break
        default: Issue.record("An offscreen attachment cannot preserve encounters through a marker gap")
        }
        let stationary = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        #expect(stationary.epoch == first.epoch && stationary.sample == first.sample)

        // Actual native clip bounds notification, not an arithmetic epoch fixture.
        let pixel = 1 / first.sample.scale
        let delta = -pixel
        let scroll = try #require(fixture.ledger.currentLazyNativeScroll(lease: lease))
        try moveNativeClip(scroll, delta: delta)
        #expect(fixture.ledger.lazyViewportEpoch != first.epoch)
        let moved = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        #expect(abs(moved.sample.offsetY - first.sample.offsetY - delta) < 0.01)
        #expect(moved.epoch != first.epoch)
        #expect(!moved.sample.isWindowVisibleOnScreen && !moved.sample.isAtPhysicalBottom)
        let repeated = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        #expect(repeated.epoch == moved.epoch)
        try moveNativeClip(scroll, delta: -delta)
        let returned = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        #expect(abs(returned.sample.offsetY - first.sample.offsetY) < 0.01 && returned.epoch != moved.epoch)
        #expect(returned.sample.isAtPhysicalBottom)
        #expect(fixture.registry.observedViewportReceipt(stamp: fixture.stamp,
            presentedIDs: fixture.ids, ledger: fixture.ledger) == nil)

        let stale = fixture.ledger.claim(scope: fixture.scope)
        #expect(stale != lease && fixture.ledger.currentLazyViewport(lease: lease) == nil)
        #expect(fixture.registry.observedViewportReceipt(stamp: fixture.stamp,
            presentedIDs: fixture.ids, ledger: fixture.ledger) == nil)
    }

    @Test("A real row can intersect a signed top viewport without ever claiming the physical bottom")
    func signedTopIntersection() {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 2260)
        func admits(_ offset: CGFloat, maximum: CGFloat = 1730) -> Bool {
            let visible = CGRect(x: 0, y: offset, width: 320, height: 530)
            return PassiveLazyViewportSample.admits(offset: offset, maximum: maximum, scale: 2,
                                                    visible: visible, bounds: bounds)
        }
        #expect(admits(-50))
        #expect(!ChatScrollLogic.isAtPhysicalBottom(offsetY: -50, maxOffsetY: 1730, backingScale: 2))
        #expect(!admits(-531))
        #expect(!admits(-50, maximum: 0))
        #expect(!admits(1731))
        #expect(!admits(.nan))
    }

    @Test("Opt-in visible native attachment classifies absent row markers without granting a viewport receipt",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_POSITIVE_LAZY_IDLE_WINDOW"] == "1"))
    func visibleEmptyMarkerClassification() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        let fixture = Fixture(), mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        // Explicitly opted-in test window, never key and never on an ordinary run.
        mount.window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 160, y: screen.visibleFrame.midY - 120))
        mount.window.showPassiveTestWindow()
        let (lease, _) = try await settled(fixture, mount: mount)
        let deadline = ContinuousClock.now + .seconds(3)
        while fixture.ledger.currentLazyViewport(lease: lease)?.sample.isWindowVisibleOnScreen != true,
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(8))
        }
        let current = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        try #require(current.sample.isWindowVisibleOnScreen)
        let registry = PassiveLazyRowRegistry()
        registry.enter(stamp: fixture.stamp)
        switch registry.idleViewportRead(stamp: fixture.stamp, presentedIDs: fixture.ids, ledger: fixture.ledger) {
        case .noRows(let actual, let mapping):
            #expect(actual == lease && mapping == current.sample.mapping)
        default: Issue.record("Same visible native document with no row registrations must be an empty marker gap")
        }
        #expect(registry.observedViewportReceipt(stamp: fixture.stamp, presentedIDs: fixture.ids,
                                                  ledger: fixture.ledger) == nil)
        try proveMarkerMembership(fixture, lease: lease, current: current.sample)
        let visible = try #require(fixture.registry.visibleAnchor(stamp: fixture.stamp, ledger: fixture.ledger))
        switch fixture.registry.idleViewportRead(stamp: fixture.stamp,
            presentedIDs: fixture.ids.filter { $0 != visible.rowID }, ledger: fixture.ledger) {
        case .invalid: break
        default: Issue.record("A visible foreign row must invalidate the current receipt")
        }
        switch registry.idleViewportRead(stamp: fixture.stamp,
            presentedIDs: fixture.ids + [fixture.ids[0]], ledger: fixture.ledger) {
        case .invalid: break
        default: Issue.record("Duplicate publication IDs cannot classify as an empty marker gap")
        }
        mount.window.orderOut(nil)
        switch registry.idleViewportRead(stamp: fixture.stamp, presentedIDs: fixture.ids, ledger: fixture.ledger) {
        case .invalid: break
        default: Issue.record("A hidden native window cannot classify an empty marker gap")
        }
    }

    private func proveMarkerMembership(_ fixture: Fixture, lease: PassiveChatRemountLedger.Lease,
                                       current: PassiveLazyViewportSample) throws {
        let scroll = try #require(fixture.ledger.currentLazyNativeScroll(lease: lease))
        let document = try #require(scroll.documentView)
        let visible = current.visibleDocumentRect, bounds = document.bounds
        let y = visible.minY - bounds.minY > 20 ? bounds.minY + 5 : bounds.maxY - 15
        let first = NSView(frame: NSRect(x: bounds.minX + 5, y: y, width: 10, height: 10))
        let duplicate = NSView(frame: NSRect(x: bounds.minX + 20, y: y, width: 10, height: 10))
        document.addSubview(first)
        document.addSubview(duplicate)
        defer {
            first.removeFromSuperview()
            duplicate.removeFromSuperview()
        }
        let allowed = Set(fixture.ids.map { Data($0.utf8) })
        let a = PassiveLazyIdleViewportRead.Marker(stamp: fixture.stamp, rowID: fixture.ids[0], view: first)
        let b = PassiveLazyIdleViewportRead.Marker(stamp: fixture.stamp, rowID: fixture.ids[0], view: duplicate)
        let foreign = PassiveLazyIdleViewportRead.Marker(stamp: fixture.stamp, rowID: "foreign", view: duplicate)
        #expect(PassiveLazyIdleViewportRead.hasExactEmptyIntersection([a], stamp: fixture.stamp,
                                                                     allowed: allowed, scroll: scroll, sample: current))
        #expect(!PassiveLazyIdleViewportRead.hasExactEmptyIntersection([a, b], stamp: fixture.stamp,
                                                                      allowed: allowed, scroll: scroll, sample: current))
        #expect(!PassiveLazyIdleViewportRead.hasExactEmptyIntersection([a, foreign], stamp: fixture.stamp,
                                                                      allowed: allowed, scroll: scroll, sample: current))
        first.isHidden = true
        #expect(!PassiveLazyIdleViewportRead.hasExactEmptyIntersection([a], stamp: fixture.stamp,
                                                                      allowed: allowed, scroll: scroll, sample: current))
    }

    @Test("Actual local window close invalidates the lazy viewport lease and late captures cannot renew it")
    func nativeLazyWindowClosingVeto() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        let (lease, first) = try await settled(fixture, mount: mount)
        // Close the actual NSWindow; do not simulate a visibility permit.
        mount.window.close()
        #expect(fixture.ledger.currentLazyViewport(lease: lease) == nil)
        #expect(fixture.ledger.lazyViewportEpoch != first.epoch)
        fixture.ledger.recordLazyViewport(lease: lease, enabled: true)
        #expect(fixture.ledger.currentLazyViewport(lease: lease) == nil)
        #expect(fixture.registry.observedViewportReceipt(stamp: fixture.stamp,
            presentedIDs: fixture.ids, ledger: fixture.ledger) == nil)
    }

    @Test("Actual lazy marker coalesces two physical epoch changes and discards a retired window signal")
    func nativeLazyViewportWakeCoalesces() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture(), oldProbe = WakeProbe()
        let mount = Mount(Content(fixture: fixture, probe: oldProbe))
        var retired = false
        defer { if !retired { mount.close() } }
        let (lease, _) = try await settled(fixture, mount: mount)
        try await waitForWake(oldProbe, after: 0)
        try await Task.sleep(for: .milliseconds(20))
        let stable = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        let scroll = try #require(fixture.ledger.currentLazyNativeScroll(lease: lease))
        let prior = oldProbe.events.count
        let pixel = 1 / stable.sample.scale
        // Both native bounds changes occur before the main queue can
        // deliver the single pending wake. No observer scans rows here.
        try moveNativeClip(scroll, delta: -pixel)
        let away = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        try moveNativeClip(scroll, delta: pixel)
        let back = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        #expect(away.epoch != stable.epoch && back.epoch != away.epoch && back.sample.isAtPhysicalBottom)
        #expect(oldProbe.events.count == prior)
        try await waitForWake(oldProbe, after: prior)
        let delivered = oldProbe.events[prior]
        #expect(delivered.lease == lease && delivered.epoch != away.epoch && delivered.epoch >= back.epoch)
        try await verifyStationaryWake(fixture, probe: oldProbe, mount: mount, lease: lease)
        #expect(fixture.registry.observedViewportReceipt(stamp: fixture.stamp,
            presentedIDs: fixture.ids, ledger: fixture.ledger) == nil)

        let beforeRetire = oldProbe.events.count
        try moveNativeClip(scroll, delta: -pixel)
        // The pending old wake must be revoked by the real native teardown,
        // not replayed on a new document with the same logical chat.
        mount.close()
        retired = true
        let nextProbe = WakeProbe()
        let replacement = Mount(Content(fixture: fixture, probe: nextProbe))
        defer { replacement.close() }
        let (newLease, _) = try await settled(fixture, mount: replacement)
        try await waitForWake(nextProbe, after: 0)
        #expect(newLease != lease && oldProbe.events.count == beforeRetire)
        #expect(nextProbe.events.contains { $0.lease == newLease })
        #expect(fixture.registry.observedViewportReceipt(stamp: fixture.stamp,
            presentedIDs: fixture.ids, ledger: fixture.ledger) == nil)
    }

    private func waitForWake(_ probe: WakeProbe, after count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while probe.events.count <= count && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(probe.events.count > count)
    }

    private func verifyStationaryWake(_ fixture: Fixture, probe: WakeProbe, mount: Mount,
                                      lease: PassiveChatRemountLedger.Lease) async throws {
        try await Task.sleep(for: .milliseconds(20))
        let stable = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        let count = probe.events.count
        mount.host.layoutSubtreeIfNeeded()
        mount.window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
        let after = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        #expect(after.epoch == stable.epoch && probe.events.count == count)
    }

    private func settled(_ fixture: Fixture, mount: Mount) async throws
        -> (PassiveChatRemountLedger.Lease, (sample: PassiveLazyViewportSample, epoch: UInt64)) {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let lease = fixture.ledger.activeLease,
               let current = fixture.ledger.currentLazyViewport(lease: lease),
               current.sample.isScrollable,
               fixture.registry.visibleAnchor(stamp: fixture.stamp, ledger: fixture.ledger) != nil {
                if current.sample.isAtPhysicalBottom { return (lease, current) }
                if let scroll = fixture.ledger.currentLazyNativeScroll(lease: lease) {
                    try moveNativeClip(scroll, delta: current.sample.maxOffsetY - current.sample.offsetY)
                }
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw FixtureError.missingNativeGeometry
    }

    private enum FixtureError: Error { case missingNativeGeometry }

    private func moveNativeClip(_ scroll: NSScrollView, delta: CGFloat) throws {
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        let sign: CGFloat = document.isFlipped ? 1 : -1
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + sign * delta))
        scroll.reflectScrolledClipView(clip)
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 320, height: 240)
            host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
