import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Native, synthetic feed using the production indexed projection, layout,
/// explicit anchors, and late-content follow decision. No live app, global
/// bridge registration, real input event, model, database, or filesystem data.
@MainActor
@Suite("Passive indexed feed anchor and late-growth geometry", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveIndexedFeedFollowTests {
    private static let viewportHeight: CGFloat = 240
    private static let rowPrefix = "passive-indexed-row-"
    private static let sentinelIdentifier = NSUserInterfaceItemIdentifier("passive-indexed-bottom")

    @MainActor @Observable
    fileprivate final class Fixture {
        let feed: ChatFeedSnapshot
        let lastRowBaseHeight: CGFloat
        var requestedAnchor: String?
        var viewportHeight: CGFloat = NativePassiveIndexedFeedFollowTests.viewportHeight
        var lastHeightAddition: CGFloat = 0

        init(lastRowBaseHeight: CGFloat = 32) {
            self.lastRowBaseHeight = lastRowBaseHeight
            let date = Date(timeIntervalSince1970: 1_700_000_000)
            let messages = (0..<12).flatMap { index in
                [
                    Message(id: "u\(index)", role: .user, content: "Synthetic question \(index)",
                            isFinished: true, timestamp: date),
                    Message(id: "a\(index)", role: .assistant, content: "Synthetic response \(index)",
                            isFinished: true, timestamp: date)
                ]
            }
            feed = ChatFeedRenderLogic.snapshot(from: messages)
        }
    }

    @Test("Index-backed native rows navigate by real message and bottom IDs")
    func indexedRowsNavigateByRealIDs() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let expectedIDs = (0..<12).flatMap { ["u\($0)", "a\($0)"] }
        try #require(fixture.feed.indexedMessages.map { $0.element.id } == expectedIDs)
        try #require(fixture.feed.lastMessageID == "a11")
        let measurement = PassiveChatViewportMeasurement(owner: .init(
            windowID: UUID(), chatID: "synthetic-indexed-one-shot-navigation", displayGeneration: UUID()))
        let mount = Mount(FeedContent(fixture: fixture, measurement: measurement))
        defer { mount.close() }

        let initial = try await settled(measurement, mount) { sample in
            sample.isAtPhysicalBottom && sample.visibleRowIDs.contains("a11")
                && sample.mountedRowIDs == Set(expectedIDs)
        }
        let scroll = try #require(scrollViews(in: mount.host).first)
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        try #require(clip.isFlipped == document.isFlipped)

        // The production modifier consumes its one-shot initial role from
        // layout. Its release must not disturb the measured native clip.
        let released = try await settled(measurement, mount) { sample in
            sample.isAtPhysicalBottom && sample.maxOffsetY == initial.maxOffsetY
                && sample.visibleRowIDs.contains("a11")
        }
        #expect(abs(released.offsetY - initial.offsetY) < 0.05)

        // The actual ScrollViewReader resolves the same indexed message ID
        // used by the production feed, without invoking any chat callbacks.
        fixture.requestedAnchor = "u6"
        let middle = try await settled(measurement, mount) { sample in
            sample.visibleRowIDs.contains("u6") && !sample.visibleRowIDs.contains("a11")
        }
        #expect(middle.offsetY < initial.offsetY)

        // An explicit anchor lookup lands in the tail area. The real feed
        // has bottom padding after its sentinel; the native clip settles to
        // the physical bottom separately, exactly as a reader may do.
        fixture.requestedAnchor = ChatScrollLogic.bottomAnchorID
        let tail = try await settled(measurement, mount) { sample in
            sample.visibleRowIDs.contains("a11") && !sample.visibleRowIDs.contains("u6")
                && sentinelVisible(in: mount.host, clip: clip, window: mount.window)
        }
        move(scroll, document: document, from: tail.offsetY, to: tail.maxOffsetY)
        let bottom = try await settled(measurement, mount) { $0.isAtPhysicalBottom }
        #expect(bottom.visibleRowIDs.contains("a11"))
    }

    @Test("Fresh native indexed feed: one physical pixel disables late growth after the production modifier consumes its initial-only anchor")
    func indexedRowsAndLateGrowthPreserveReadingPosition() async throws {
        try await verifyPixelUpGrowth(lastRowBaseHeight: 32)
    }

    @Test("Fractional-point last row uses the same physical-pixel live follow boundary")
    func fractionalLastRowPreservesReadingPosition() async throws {
        try await verifyPixelUpGrowth(lastRowBaseHeight: 32.25)
    }

    private func verifyPixelUpGrowth(lastRowBaseHeight: CGFloat) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture(lastRowBaseHeight: lastRowBaseHeight)
        let expectedIDs = (0..<12).flatMap { ["u\($0)", "a\($0)"] }
        try #require(fixture.feed.indexedMessages.map { $0.element.id } == expectedIDs)
        try #require(fixture.feed.lastMessageID == "a11")
        let measurement = PassiveChatViewportMeasurement(owner: .init(
            windowID: UUID(), chatID: "synthetic-indexed-one-shot-\(lastRowBaseHeight)", displayGeneration: UUID()))
        let mount = Mount(FeedContent(fixture: fixture, measurement: measurement))
        defer { mount.close() }
        let initial = try await settled(measurement, mount) { sample in
            sample.isAtPhysicalBottom && sample.visibleRowIDs.contains("a11")
                && sample.mountedRowIDs == Set(expectedIDs)
        }
        let scroll = try #require(scrollViews(in: mount.host).first)
        let document = try #require(scroll.documentView)
        try #require(scroll.contentView.isFlipped == document.isFlipped)
        try #require(initial.maxOffsetY > 80)
        print("P01_NATIVE_FRACTIONAL requestedLastHeight=\(lastRowBaseHeight) documentHeight=\(document.bounds.height) maxOffset=\(initial.maxOffsetY) offset=\(initial.offsetY) backingScale=\(initial.backingScale)")
        // The production modifier consumes its one-shot initial role from
        // layout. Its release must not disturb the measured native clip.
        let released = try await settled(measurement, mount) { sample in
            sample.isAtPhysicalBottom && sample.maxOffsetY == initial.maxOffsetY
                && sample.visibleRowIDs.contains("a11")
        }
        #expect(abs(released.offsetY - initial.offsetY) < 0.05)

        // Fresh native mount: no ScrollViewReader request has ever run.
        move(scroll, document: document, from: initial.offsetY, to: initial.maxOffsetY - 80)
        let away = try await settled(measurement, mount) {
            !$0.isAtPhysicalBottom && abs($0.maxOffsetY - $0.offsetY - 80) < 0.05
        }
        move(scroll, document: document, from: away.offsetY, to: away.maxOffsetY)
        let bottom = try await settled(measurement, mount) { $0.isAtPhysicalBottom }
        #expect(fixture.requestedAnchor == nil)
        let tracking = ChatScrollTracking()
        tracking.rememberLiveTail(nativeSnapshot(bottom, scroll: scroll, document: document),
                                  backingScale: bottom.backingScale)

        let pixel = 1 / bottom.backingScale
        move(scroll, document: document, from: bottom.offsetY, to: bottom.maxOffsetY - pixel)
        let reading = try await settled(measurement, mount) {
            !$0.isAtPhysicalBottom && abs($0.maxOffsetY - $0.offsetY - pixel) < 0.05
        }
        // Simulate only late visual growth of the existing last response.
        // Keep the stale follow latch exactly as if no scroll callback has
        // yet caught up; do not modify IDs or any actual message state.
        fixture.lastHeightAddition = 80
        let grown = try await settled(measurement, mount) {
            $0.maxOffsetY > reading.maxOffsetY + 70
        }
        #expect(abs(grown.maxOffsetY - reading.maxOffsetY - 80) < 1)
        #expect(abs(grown.offsetY - reading.offsetY) < 0.05)
        #expect(grown.mountedRowIDs == Set(expectedIDs))
        #expect(!grown.isAtPhysicalBottom)

        var pins = 0
        tracking.followLiveTailIfAllowed(nativeSnapshot(grown, scroll: scroll, document: document),
                                        wasFollowing: true, backingScale: grown.backingScale) {
            // If the production decision erroneously permits a pin, execute
            // the actual fixture clip scroll; do not substitute a fake action.
            pins += 1
            move(scroll, document: document, from: grown.offsetY, to: grown.maxOffsetY)
            guard let landed = measurement.snapshot(for: measurement.owner) else {
                Issue.record("Native fixture pin could not be measured")
                return .empty
            }
            return nativeSnapshot(landed, scroll: scroll, document: document)
        }
        #expect(pins == 0)
        #expect(tracking.releasedByLiveOffset)
        let final = try await settled(measurement, mount) { $0.maxOffsetY == grown.maxOffsetY }
        #expect(abs(final.offsetY - reading.offsetY) < 0.05)
        #expect(!final.isAtPhysicalBottom)
    }

    @Test("At the exact native bottom, growth is followed once by the existing live-tail gate")
    func exactBottomFollowsLateGrowthOnce() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        let expectedIDs = Set(fixture.feed.indexedMessages.map { $0.element.id })
        let measurement = PassiveChatViewportMeasurement(owner: .init(
            windowID: UUID(), chatID: "synthetic-indexed-one-shot-exact-tail", displayGeneration: UUID()))
        let mount = Mount(FeedContent(fixture: fixture, measurement: measurement))
        defer { mount.close() }
        let initial = try await settled(measurement, mount) {
            $0.isAtPhysicalBottom && $0.visibleRowIDs.contains("a11")
                && $0.mountedRowIDs == expectedIDs
        }
        try #require(initial.offsetY == initial.maxOffsetY)
        let scroll = try #require(scrollViews(in: mount.host).first)
        let document = try #require(scroll.documentView)
        try #require(scroll.contentView.isFlipped == document.isFlipped)
        let bottom = try await settled(measurement, mount) {
            $0.isAtPhysicalBottom && $0.maxOffsetY == initial.maxOffsetY
                && $0.visibleRowIDs.contains("a11")
        }
        #expect(abs(bottom.offsetY - initial.offsetY) < 0.05)
        try #require(bottom.offsetY == bottom.maxOffsetY)
        let tracking = ChatScrollTracking()
        tracking.rememberLiveTail(nativeSnapshot(bottom, scroll: scroll, document: document),
                                  backingScale: bottom.backingScale)
        fixture.lastHeightAddition = 80
        let grown = try await settled(measurement, mount) {
            $0.maxOffsetY > bottom.maxOffsetY + 70
        }
        #expect(abs(grown.maxOffsetY - bottom.maxOffsetY - 80) < 1)
        #expect(abs(grown.offsetY - bottom.offsetY) < 0.05)
        #expect(!grown.isAtPhysicalBottom)
        var pins = 0
        tracking.followLiveTailIfAllowed(nativeSnapshot(grown, scroll: scroll, document: document),
                                        wasFollowing: true, backingScale: grown.backingScale) {
            pins += 1
            move(scroll, document: document, from: grown.offsetY, to: grown.maxOffsetY)
            guard let landed = measurement.snapshot(for: measurement.owner) else {
                Issue.record("Native fixture pin could not be measured")
                return .empty
            }
            return nativeSnapshot(landed, scroll: scroll, document: document)
        }
        #expect(pins == 1)
        #expect(!tracking.releasedByLiveOffset)
        let final = try await settled(measurement, mount) {
            $0.isAtPhysicalBottom && $0.visibleRowIDs.contains("a11")
        }
        #expect(final.offsetY == final.maxOffsetY)
        #expect(final.mountedRowIDs == expectedIDs)
        tracking.followLiveTailIfAllowed(nativeSnapshot(final, scroll: scroll, document: document),
                                        wasFollowing: true, backingScale: final.backingScale) {
            pins += 1
            return nativeSnapshot(final, scroll: scroll, document: document)
        }
        #expect(pins == 1)
    }

    private func nativeSnapshot(_ measurement: PassiveChatViewportMeasurement.Snapshot,
                                scroll: NSScrollView, document: NSView) -> ChatScrollBridge.Snapshot {
        ChatScrollBridge.Snapshot(offsetY: measurement.offsetY, maxOffsetY: measurement.maxOffsetY,
                                  viewportHeight: scroll.contentView.bounds.height,
                                  documentHeight: document.bounds.height,
                                  isAtBottom: measurement.isAtPhysicalBottom,
                                  isAtTop: measurement.offsetY <= 0)
    }

    private func move(_ scroll: NSScrollView, document: NSView, from: CGFloat, to: CGFloat) {
        let clip = scroll.contentView
        let sign: CGFloat = document.isFlipped ? 1 : -1
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * (to - from)))
        scroll.reflectScrolledClipView(clip)
    }

    private enum GeometryFailure: Error { case unsettled }

    private func settled(_ measurement: PassiveChatViewportMeasurement, _ mount: Mount,
                         matching: (PassiveChatViewportMeasurement.Snapshot) -> Bool) async throws
    -> PassiveChatViewportMeasurement.Snapshot {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: PassiveChatViewportMeasurement.Snapshot?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let sample = measurement.snapshot(for: measurement.owner),
               sample.maxOffsetY > 0, matching(sample),
               let reference = referenceVisibleRows(mount), !reference.isEmpty,
               sample.visibleRowIDs == reference {
                if previous == sample { return sample }
                previous = sample
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw GeometryFailure.unsettled
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func leaves(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { leaves(in: $0) }
    }

    private func positive(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width > 0 && rect.height > 0
            && rect.minX.isFinite && rect.minY.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
    }

    private func visible(_ view: NSView, clip: NSClipView, window: NSWindow) -> Bool {
        view.window === window && !view.isHiddenOrHasHiddenAncestor
            && positive(view.bounds.intersection(view.visibleRect))
            && positive(view.convert(view.bounds, to: clip).intersection(clip.bounds))
    }

    private func referenceVisibleRows(_ mount: Mount) -> Set<String>? {
        guard let scroll = scrollViews(in: mount.host).first, scroll.window === mount.window,
              scrollViews(in: mount.host).count == 1 else { return nil }
        let clip = scroll.contentView
        return Set(leaves(in: mount.host).compactMap { view in
            guard let raw = view.identifier?.rawValue, raw.hasPrefix(Self.rowPrefix),
                  view is NSTextField, view.enclosingScrollView === scroll,
                  visible(view, clip: clip, window: mount.window) else { return nil }
            return String(raw.dropFirst(Self.rowPrefix.count))
        })
    }

    private func sentinelVisible(in host: NSView, clip: NSClipView, window: NSWindow) -> Bool {
        leaves(in: host).contains {
            $0.identifier == Self.sentinelIdentifier && visible($0, clip: clip, window: window)
        }
    }

    private struct FeedContent: View {
        let fixture: Fixture
        let measurement: PassiveChatViewportMeasurement

        var body: some View {
            ScrollViewReader { proxy in
                ScrollView {
                    ChatFeedStackLayout.make(
                        usesEagerStack: true,
                        viewportHeight: fixture.viewportHeight,
                        loadingIndicator: { EmptyView() },
                        rows: {
                            ForEach(fixture.feed.indexedMessages, id: \.element.id) { _, message in
                                FixtureRow(id: message.id, text: message.content)
                                    .frame(width: 240, height: message.id == fixture.feed.lastMessageID
                                        ? fixture.lastRowBaseHeight + fixture.lastHeightAddition : 32)
                                    .id(message.id)
                                    .background(
                                        PassiveChatViewportMarker(measurement: measurement, rowID: message.id)
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    )
                            }
                            FixtureSentinel()
                                .frame(width: 240, height: 1)
                                .id(ChatScrollLogic.bottomAnchorID)
                        }
                    )
                    .background(
                        PassiveChatViewportMarker(measurement: measurement)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    )
                }
                .chatScrollSpaceReporter()
                .modifier(ChatScrollSystemSignals(viewportHeight: Binding(
                    get: { fixture.viewportHeight }, set: { fixture.viewportHeight = $0 })))
                .onChange(of: fixture.requestedAnchor) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }

    private struct FixtureRow: NSViewRepresentable {
        let id: String
        let text: String

        func makeNSView(context: Context) -> NSTextField {
            let field = NSTextField(labelWithString: text)
            field.identifier = NSUserInterfaceItemIdentifier(NativePassiveIndexedFeedFollowTests.rowPrefix + id)
            return field
        }

        func updateNSView(_ nsView: NSTextField, context: Context) {
            nsView.stringValue = text
            nsView.identifier = NSUserInterfaceItemIdentifier(NativePassiveIndexedFeedFollowTests.rowPrefix + id)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height else { return nil }
            return CGSize(width: width, height: height)
        }
    }

    private struct FixtureSentinel: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = NativePassiveIndexedFeedFollowTests.sentinelIdentifier
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {}
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height else { return nil }
            return CGSize(width: width, height: height)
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
                               height: NativePassiveIndexedFeedFollowTests.viewportHeight)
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
