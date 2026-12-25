import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

/// Same outer window/chat, but the visible feed branch is actually removed and
/// recreated. Uses the production scroll-signal modifier, a local native
/// viewport receipt, and no application state, model, real input or profile.
@MainActor
@Suite("Native passive scroll remount", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveScrollRemountTests {
    private static let viewportHeight: CGFloat = 240

    @MainActor @Observable
    fileprivate final class Scenario {
        let windowOwner: UUID
        let chatID: String
        let messages = (0..<24).map {
            Message(id: "row-\($0)", role: $0.isMultiple(of: 2) ? .user : .assistant,
                    content: "Synthetic row \($0)", isFinished: true,
                    timestamp: Date(timeIntervalSince1970: 1_700_000_000))
        }
        var shown = true
        var allowInitialTail = true
        @ObservationIgnored var observeLocalClip = false
        @ObservationIgnored let localLedger = PassiveChatRemountLedger()

        var remountScope: PassiveChatRemountLedger.Scope? {
            .init(sceneID: windowOwner, chatID: chatID, projectRoot: "synthetic-local-remount")
        }
        var lastHeightAddition: CGFloat = 0
        var measurement: PassiveChatViewportMeasurement

        init() {
            let windowID = UUID()
            let chat = "synthetic-same-chat"
            windowOwner = windowID
            chatID = chat
            measurement = PassiveChatViewportMeasurement(owner: .init(
                windowID: windowID, chatID: chat, displayGeneration: UUID()))
        }

        func replaceDisplay(allow: Bool) {
            allowInitialTail = allow
            lastHeightAddition = 0
            measurement = PassiveChatViewportMeasurement(owner: .init(
                windowID: windowOwner, chatID: chatID, displayGeneration: UUID()))
        }
    }

    @Test("An allowed same-chat remount gets a fresh initial offset; a vetoed remount never pins")
    func remountUsesLocalAnchorState() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let scenario = Scenario()
        let expectedIDs = Set(scenario.messages.map(\.id))
        let fixture = Mount(Branch(scenario: scenario))
        defer { fixture.close() }

        let firstMeasurement = scenario.measurement
        let firstBottom = try await settled(scenario, fixture) {
            $0.isAtPhysicalBottom && $0.visibleRowIDs.contains("row-23")
                && $0.mountedRowIDs == expectedIDs
        }
        let first = try #require(scrolls(fixture.host).first)
        let firstClip = first.contentView
        let firstReading = try await verifyOnePixelGrowth(
            scenario, fixture, bottom: firstBottom, expectedIDs: expectedIDs)
        // This remount is requested from an actual tail position, not a stale
        // following latch. The production modifier must initialize a fresh
        // per-mount state rather than reusing the consumed first state.
        try move(first, from: firstReading.offsetY, to: firstReading.maxOffsetY)
        _ = try await settled(scenario, fixture) { $0.isAtPhysicalBottom }
        scenario.shown = false
        try await waitUntilRemoved(fixture, previous: firstMeasurement)
        scenario.replaceDisplay(allow: true)
        let secondMeasurement = scenario.measurement
        #expect(firstMeasurement.owner != secondMeasurement.owner)
        scenario.shown = true
        let secondBottom = try await settled(scenario, fixture) {
            $0.isAtPhysicalBottom && $0.visibleRowIDs.contains("row-23")
                && $0.mountedRowIDs == expectedIDs
        }
        let second = try #require(scrolls(fixture.host).first)
        #expect(second !== first)
        #expect(second.contentView !== firstClip)
        #expect(firstMeasurement.snapshot(for: firstMeasurement.owner) == nil)
        #expect(secondMeasurement.snapshot(for: firstMeasurement.owner) == nil)
        let secondReading = try await verifyOnePixelGrowth(
            scenario, fixture, bottom: secondBottom, expectedIDs: expectedIDs)
        #expect(!secondReading.isAtPhysicalBottom)

        // Same chat/outer window, but the caller explicitly vetoes initial
        // tail placement because it recorded a reader above the bottom.
        // This proves no implicit bottom jump; it does not claim restoration
        // of the old reading position by this modifier.
        let secondClip = second.contentView
        scenario.shown = false
        try await waitUntilRemoved(fixture, previous: secondMeasurement)
        scenario.replaceDisplay(allow: false)
        let thirdMeasurement = scenario.measurement
        scenario.shown = true
        let thirdStart = try await settled(scenario, fixture) {
            !$0.isAtPhysicalBottom && $0.mountedRowIDs == expectedIDs
        }
        let third = try #require(scrolls(fixture.host).first)
        #expect(third !== second)
        #expect(third.contentView !== secondClip)
        #expect(secondMeasurement.snapshot(for: secondMeasurement.owner) == nil)
        #expect(thirdMeasurement.snapshot(for: secondMeasurement.owner) == nil)
        scenario.lastHeightAddition = 80
        let thirdGrown = try await settled(scenario, fixture) {
            $0.maxOffsetY > thirdStart.maxOffsetY + 70
        }
        #expect(abs(thirdGrown.maxOffsetY - thirdStart.maxOffsetY - 80) < 1)
        #expect(abs(thirdGrown.offsetY - thirdStart.offsetY) < 0.05)
        #expect(!thirdGrown.isAtPhysicalBottom)
    }

    @Test("Production marker preserves a true tail and vetoes immediate stale one-pixel remount")
    func automaticMarkerReceiptForImmediateRemount() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let scenario = Scenario()
        scenario.observeLocalClip = true
        let fixture = Mount(Branch(scenario: scenario))
        defer { fixture.close() }
        let ledger = scenario.localLedger
        let scope = try #require(scenario.remountScope)

        let original = scenario.measurement
        let originalBottom = try await settled(scenario, fixture) { $0.isAtPhysicalBottom }
        let originalLease = try #require(ledger.activeLease)
        try #require(originalLease.scope == scope)
        try checkReceipt(ledger.receipt, matches: originalBottom, lease: originalLease)
        let originalScroll = try #require(scrolls(fixture.host).first)
        scenario.shown = false
        try await waitUntilRemoved(fixture, previous: original)
        let tailDeparture = try #require(ledger.receipt)
        #expect(tailDeparture.lease == originalLease)
        #expect(tailDeparture.geometry.isAtPhysicalBottom)
        #expect(ledger.allowsInitialTail(for: scope))

        scenario.replaceDisplay(allow: true)
        scenario.shown = true
        let readingMeasurement = scenario.measurement
        let bottom = try await settled(scenario, fixture) { $0.isAtPhysicalBottom }
        let scroll = try #require(scrolls(fixture.host).first)
        #expect(scroll !== originalScroll)
        let readingLease = try #require(ledger.activeLease)
        #expect(readingLease != originalLease)
        try #require(readingLease.scope == scope)
        try checkReceipt(ledger.receipt, matches: bottom, lease: readingLease)
        ledger.record(lease: originalLease, geometry: tailDeparture.geometry)
        #expect(ledger.rebind(lease: originalLease, scope: scope) == nil)
        #expect(ledger.activeLease == readingLease)
        try checkReceipt(ledger.receipt, matches: bottom, lease: readingLease)

        // No await: actual one-physical-pixel native movement, with the old UI
        // latch still true, must synchronously change the production receipt.
        let pixel = 1 / bottom.backingScale
        try move(scroll, from: bottom.offsetY, to: bottom.maxOffsetY - pixel)
        let actual = try #require(readingMeasurement.snapshot(for: readingMeasurement.owner))
        try #require(!actual.isAtPhysicalBottom)
        try #require(abs(actual.maxOffsetY - actual.offsetY - pixel) < 0.05)
        try checkReceipt(ledger.receipt, matches: actual, lease: readingLease)
        #expect(scenario.allowInitialTail)
        scenario.shown = false
        try await waitUntilRemoved(fixture, previous: readingMeasurement)
        let awayDeparture = try #require(ledger.receipt)
        #expect(awayDeparture.lease == readingLease)
        #expect(!awayDeparture.geometry.isAtPhysicalBottom)
        #expect(abs(awayDeparture.geometry.maxOffsetY - awayDeparture.geometry.offsetY - pixel) < 0.05)
        #expect(!ledger.allowsInitialTail(for: scope))

        // The stale UI latch remains true. No fixture veto or manual observer
        // is involved: the actual production modifier consumes the receipt.
        scenario.replaceDisplay(allow: true)
        #expect(scenario.allowInitialTail)
        scenario.shown = true
        let remounted = try await settled(scenario, fixture) { _ in true }
        let finalLease = try #require(ledger.activeLease)
        #expect(finalLease != readingLease)
        #expect(finalLease.scope == scope)
        #expect(!remounted.isAtPhysicalBottom)
        #expect(!remounted.visibleRowIDs.contains("row-23"))
        scenario.lastHeightAddition = 80
        let grown = try await settled(scenario, fixture) { $0.maxOffsetY > remounted.maxOffsetY + 70 }
        #expect(abs(grown.offsetY - remounted.offsetY) < 0.05)
        #expect(!grown.isAtPhysicalBottom)
        try checkReceipt(ledger.receipt, matches: grown, lease: finalLease)
    }

    @Test("Unknown scope and reattachment invalidate receipts; stale lease cannot claim or end another visit")
    func ledgerRejectsStaleRebindAndUnknownScope() throws {
        let ledger = PassiveChatRemountLedger()
        let scene = UUID()
        let first = try #require(PassiveChatRemountLedger.Scope(
            sceneID: scene, chatID: "same", projectRoot: "root-a"))
        let foreign = try #require(PassiveChatRemountLedger.Scope(
            sceneID: UUID(), chatID: "same", projectRoot: "root-a"))
        let differentRoot = try #require(PassiveChatRemountLedger.Scope(
            sceneID: scene, chatID: "same", projectRoot: "root-b"))
        #expect(!ledger.allowsInitialTail(for: nil))
        #expect(ledger.allowsInitialTail(for: first)) // first known display
        let firstLease = ledger.claim(scope: first)
        #expect(!ledger.allowsInitialTail(for: first)) // this visit is still unmeasured
        let rebound = try #require(ledger.rebind(lease: firstLease, scope: first))
        #expect(rebound != firstLease)
        #expect(ledger.receipt == nil)
        #expect(ledger.rebind(lease: firstLease, scope: foreign) == nil)
        ledger.end(lease: firstLease)
        #expect(ledger.activeLease == rebound)
        let changed = try #require(ledger.rebind(lease: rebound, scope: differentRoot))
        #expect(changed.scope == differentRoot)
        #expect(ledger.receipt == nil)
        #expect(!ledger.allowsInitialTail(for: differentRoot))
        #expect(ledger.allowsInitialTail(for: foreign)) // new known display, never previous receipt
        let unknown = try #require(ledger.rebind(lease: changed, scope: nil))
        #expect(!ledger.allowsInitialTail(for: first))
        #expect(!ledger.allowsInitialTail(for: foreign))
        ledger.end(lease: changed)
        #expect(ledger.activeLease == unknown)
        ledger.end(lease: unknown)
        #expect(ledger.activeLease == nil)
        #expect(ledger.receipt == nil)
    }

    private func checkReceipt(
        _ prior: PassiveChatRemountLedger.Receipt?,
        matches sample: PassiveChatViewportMeasurement.Snapshot,
        lease: PassiveChatRemountLedger.Lease
    ) throws {
        let receipt = try #require(prior)
        #expect(receipt.lease == lease)
        #expect(abs(receipt.geometry.offsetY - sample.offsetY) < 0.05)
        #expect(abs(receipt.geometry.maxOffsetY - sample.maxOffsetY) < 0.05)
        #expect(receipt.geometry.backingScale == sample.backingScale)
        #expect(receipt.geometry.isAtPhysicalBottom == sample.isAtPhysicalBottom)
    }

    /// Native clip movement by exactly one physical pixel, followed by growth
    /// of the existing last row. No application follow callback or user event
    /// is involved: any movement to the bottom is an implicit SwiftUI anchor.
    private func verifyOnePixelGrowth(
        _ scenario: Scenario, _ fixture: Mount,
        bottom: PassiveChatViewportMeasurement.Snapshot, expectedIDs: Set<String>
    ) async throws -> PassiveChatViewportMeasurement.Snapshot {
        let scroll = try #require(scrolls(fixture.host).first)
        try #require(bottom.offsetY == bottom.maxOffsetY && bottom.maxOffsetY > 80)
        let pixel = 1 / bottom.backingScale
        try move(scroll, from: bottom.offsetY, to: bottom.maxOffsetY - pixel)
        let reading = try await settled(scenario, fixture) {
            !$0.isAtPhysicalBottom && abs($0.maxOffsetY - $0.offsetY - pixel) < 0.05
        }
        scenario.lastHeightAddition = 80
        let grown = try await settled(scenario, fixture) {
            $0.maxOffsetY > reading.maxOffsetY + 70
        }
        #expect(abs(grown.maxOffsetY - reading.maxOffsetY - 80) < 1)
        #expect(abs(grown.offsetY - reading.offsetY) < 0.05)
        #expect(grown.mountedRowIDs == expectedIDs)
        #expect(!grown.isAtPhysicalBottom)
        return grown
    }

    private enum Unsettled: Error { case viewport, removal }

    private func waitUntilRemoved(
        _ fixture: Mount, previous: PassiveChatViewportMeasurement
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            fixture.host.layoutSubtreeIfNeeded()
            fixture.window.displayIfNeeded()
            if scrolls(fixture.host).isEmpty, previous.snapshot(for: previous.owner) == nil {
                return
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw Unsettled.removal
    }

    private func settled(
        _ scenario: Scenario, _ fixture: Mount,
        matches: (PassiveChatViewportMeasurement.Snapshot) -> Bool
    ) async throws -> PassiveChatViewportMeasurement.Snapshot {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: PassiveChatViewportMeasurement.Snapshot?
        repeat {
            fixture.host.layoutSubtreeIfNeeded()
            fixture.window.displayIfNeeded()
            let native = scrolls(fixture.host)
            let measurement = scenario.measurement
            if let sample = measurement.snapshot(for: measurement.owner),
               native.count == 1, let scroll = native.first,
               let document = scroll.documentView, sample.maxOffsetY > 0,
               !sample.visibleRowIDs.isEmpty, matches(sample) {
                let rect = document.convert(scroll.contentView.bounds, from: scroll.contentView)
                let offset = document.isFlipped ? rect.minY - document.bounds.minY :
                    document.bounds.maxY - rect.maxY
                if abs(sample.offsetY - offset) < 0.05 && previous == sample { return sample }
                previous = sample
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw Unsettled.viewport
    }

    private func scrolls(_ root: NSView) -> [NSScrollView] {
        if let scroll = root as? NSScrollView { return [scroll] }
        return root.subviews.flatMap { scrolls($0) }
    }

    private func move(_ scroll: NSScrollView, from: CGFloat, to: CGFloat) throws {
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        try #require(clip.isFlipped == document.isFlipped)
        let sign: CGFloat = document.isFlipped ? 1 : -1
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * (to - from)))
        scroll.reflectScrolledClipView(clip)
    }

    private struct Branch: View {
        let scenario: Scenario

        var body: some View {
            // No explicit .id forcing identity or replacing the outer host:
            // disappearance and reappearance of this conditional branch
            // must create the new local modifier and native clip.
            if scenario.shown {
                Feed(scenario: scenario)
            } else {
                Color.clear
            }
        }
    }

    private struct Feed: View {
        let scenario: Scenario
        @State private var viewportHeight: CGFloat = NativePassiveScrollRemountTests.viewportHeight

        var body: some View {
            let measurement = scenario.measurement
            let feed = ChatFeedRenderLogic.snapshot(from: scenario.messages)
            ScrollView {
                ChatFeedStackLayout.make(
                    usesEagerStack: true,
                    viewportHeight: NativePassiveScrollRemountTests.viewportHeight,
                    loadingIndicator: { EmptyView() },
                    rows: {
                        ForEach(feed.indexedMessages, id: \.element.id) { _, message in
                            Text(message.content)
                                .frame(width: 240, height: 32 + (message.id == feed.lastMessageID
                                                                ? scenario.lastHeightAddition : 0))
                                .background(PassiveChatViewportMarker(measurement: measurement, rowID: message.id)
                                    .allowsHitTesting(false).accessibilityHidden(true))
                        }
                        Color.clear.frame(width: 240, height: 1)
                            .id(ChatScrollLogic.bottomAnchorID)
                    }
                )
                .background(PassiveChatViewportMarker(measurement: measurement)
                    .allowsHitTesting(false).accessibilityHidden(true))
                .background {
                    if scenario.observeLocalClip {
                        PassiveChatRemountMarker(ledger: scenario.localLedger, scope: scenario.remountScope)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
            }
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                                               allowsInitialTailPlacement: scenario.allowInitialTail,
                                               priorNativeTailEligible: !scenario.observeLocalClip
                                                    || scenario.localLedger.allowsInitialTail(for: scenario.remountScope)))
        }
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
            let frame = NSRect(x: -20_000, y: -20_000, width: 320,
                               height: NativePassiveScrollRemountTests.viewportHeight)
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


