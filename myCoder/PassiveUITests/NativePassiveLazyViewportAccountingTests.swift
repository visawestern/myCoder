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
    private struct Content: View {
        let fixture: Fixture
        @State private var viewportHeight: CGFloat = 240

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
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.scope)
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
