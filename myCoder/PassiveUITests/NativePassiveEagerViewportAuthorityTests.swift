import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

/// Synthetic offscreen window only; no focus acquisition, active workflow,
/// profile, or request. The independently user-started normal synthetic app
/// proved actual unoccluded authority (visible bit 2 present), one-pixel
/// transition, settled older motion, true-bottom input settle and close veto.
/// This automatic test deliberately proves only the offscreen negative.
@MainActor
@Suite("Native passive eager viewport authority", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveEagerViewportAuthorityTests {
    @MainActor @Observable
    final class Fixture {
        let scope: PassiveChatRemountLedger.Scope
        let ids = (0..<26).map { "authority-" + String($0) }
        var stamp: PassiveEagerRevealAnchorController.Stamp
        @ObservationIgnored let ledger = PassiveChatRemountLedger()
        @ObservationIgnored let controller = PassiveEagerRevealAnchorController()
        @ObservationIgnored var packets: [PassiveEagerAnchorFramePacket] = []
        @ObservationIgnored var wakes = 0

        init() {
            let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture-authority", displayGeneration: UUID())
            scope = .init(sceneID: owner.windowID, chatID: owner.chatID, projectRoot: "fixture-authority-root")!
            stamp = .init(owner: owner, revision: UUID(), layoutRevision: UUID(), projectRoot: scope.projectRoot)
        }
    }

    private struct Content: View {
        let fixture: Fixture
        @State private var viewportHeight: CGFloat = 240

        var body: some View {
            let stamp = fixture.stamp
            ScrollView {
                ChatFeedStackLayout.make(usesEagerStack: true, viewportHeight: viewportHeight,
                    loadingIndicator: { EmptyView() }, rows: {
                        ForEach(fixture.ids, id: \.self) { id in
                            Text(id).frame(width: 220, height: 32)
                                .id(id)
                                .chatRowFrameReporter(id: id, isUser: false, passiveAnchorStamp: stamp)
                        }
                        Color.clear.frame(height: 1)
                    })
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.scope,
                        revealController: fixture.controller, revealOwner: stamp.owner,
                        onViewportTransition: { fixture.wakes += 1 })
                        .allowsHitTesting(false).accessibilityHidden(true))
                    .passiveEagerAnchorContentExtent(stamp: stamp)
                    .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                        fixture.packets = packets
                        DispatchQueue.main.async {
                            guard fixture.stamp == stamp, fixture.packets == packets else { return }
                            _ = fixture.controller.publishFrames(packets, stamp: stamp, presentedIDs: fixture.ids)
                        }
                    }
            }
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight))
        }
    }

    @Test("An offscreen native bottom cannot authorize a passive viewport")
    func offscreenViewport() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let offscreen = Fixture()
        let hiddenMount = Mount(Content(fixture: offscreen), visibleOnScreen: false)
        defer { hiddenMount.close() }
        let limit = ContinuousClock.now + .seconds(5)
        repeat {
            hiddenMount.host.layoutSubtreeIfNeeded()
            hiddenMount.window.displayIfNeeded()
            if offscreen.controller.visibleAnchor(stamp: offscreen.stamp, presentedIDs: offscreen.ids) != nil { break }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < limit
        try #require(offscreen.controller.visibleAnchor(stamp: offscreen.stamp, presentedIDs: offscreen.ids) != nil)
        #expect(!NSScreen.screens.contains { $0.frame.intersects(hiddenMount.window.frame) })
        #expect(offscreen.controller.viewportReceipt(stamp: offscreen.stamp, presentedIDs: offscreen.ids) == nil)
        _ = offscreen.ledger.claim(scope: offscreen.scope)
        #expect(offscreen.controller.visibleAnchor(stamp: offscreen.stamp, presentedIDs: offscreen.ids) == nil)
        #expect(offscreen.controller.viewportReceipt(stamp: offscreen.stamp, presentedIDs: offscreen.ids) == nil)
    }


    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V, visibleOnScreen: Bool = false) {
            precondition(!visibleOnScreen, "Automatic native fixture must remain offscreen")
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
