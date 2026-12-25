import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Opt-in fixture uses the production passive stack geometry, native row leaves
/// and scene-local markers in two offscreen windows. No global scroll bridge,
/// live chat, real user event, AppState, provider or profile.
@MainActor
@Suite("Passive viewport native geometry", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveChatViewportMeasurementTests {
    private static let viewportHeight: CGFloat = 240
    private static let rowPrefix = "passive-fixture-row-"

    @Test("Independent windows report visible user and response rows and actual physical bottom")
    func independentViewportGeometry() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let first = PassiveChatViewportMeasurement(owner: .init(
            windowID: UUID(), chatID: "same-fixture-chat", displayGeneration: UUID()))
        let second = PassiveChatViewportMeasurement(owner: .init(
            windowID: UUID(), chatID: "same-fixture-chat", displayGeneration: UUID()))
        let a = Mount(FixtureContent(measurement: first, eager: true), index: 0)
        let b = Mount(FixtureContent(measurement: second, eager: false), index: 1)
        defer { a.close(); b.close() }

        let initialA = try await settled(first, a)
        let initialB = try await settled(second, b)
        #expect(initialA.isAtPhysicalBottom)
        #expect(initialB.isAtPhysicalBottom)
        #expect(initialA.visibleRowIDs.contains("a11"))
        #expect(initialB.visibleRowIDs.contains("a11"))
        #expect(first.snapshot(for: second.owner) == nil)
        #expect(second.snapshot(for: first.owner) == nil)
        let returnedOwner = ChatTurnDisplayPolicy.Owner(
            windowID: first.owner.windowID, chatID: first.owner.chatID, displayGeneration: UUID())
        #expect(first.snapshot(for: returnedOwner) == nil)

        let scroll = try #require(scrollViews(in: a.host).first)
        try #require(scrollViews(in: a.host).count == 1)
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        try #require(clip.isFlipped == document.isFlipped)
        let pixel = 1 / initialA.backingScale

        // Move only the fixture's own clip, not mouse, keyboard, or a live app.
        let sign: CGFloat = document.isFlipped ? 1 : -1
        let fromBottom = initialA.maxOffsetY - pixel - initialA.offsetY
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * fromBottom))
        scroll.reflectScrolledClipView(clip)
        let raised = try await settled(first, a)
        #expect(abs(raised.maxOffsetY - raised.offsetY - pixel) < 0.05)
        #expect(!raised.isAtPhysicalBottom)
        #expect(try await settled(second, b) == initialB)

        let back = raised.maxOffsetY - raised.offsetY
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * back))
        scroll.reflectScrolledClipView(clip)
        let returned = try await settled(first, a)
        #expect(returned.isAtPhysicalBottom)

        // Scroll to the start to verify actual response rows, not just the
        // last response and users. Other scene with identical IDs stays put.
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y - sign * returned.offsetY))
        scroll.reflectScrolledClipView(clip)
        let top = try await settled(first, a)
        #expect(top.visibleRowIDs.contains("u0"))
        #expect(top.visibleRowIDs.contains("a0"))
        #expect(!top.visibleRowIDs.contains("a11"))
        #expect(try await settled(second, b) == initialB)
    }

    private func settled(_ measurement: PassiveChatViewportMeasurement,
                         _ mount: Mount) async throws -> PassiveChatViewportMeasurement.Snapshot {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: PassiveChatViewportMeasurement.Snapshot?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let sample = measurement.snapshot(for: measurement.owner),
               sample.maxOffsetY > 0,
               let reference = referenceVisibleRows(mount),
               !reference.isEmpty, sample.visibleRowIDs == reference,
               sample.visibleRowIDs.isSubset(of: sample.mountedRowIDs) {
                if previous == sample { return sample }
                previous = sample
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw GeometryFailure.unsettled
    }

    private enum GeometryFailure: Error { case unsettled }

    // Actual mounted NSTextField leaves provide a separate rectangle reference.
    // The measurement component never inspects these test leaf identifiers.
    private func referenceVisibleRows(_ mount: Mount) -> Set<String>? {
        guard let scroll = scrollViews(in: mount.host).first, scroll.window === mount.window,
              scrollViews(in: mount.host).count == 1 else { return nil }
        let clip = scroll.contentView
        return Set(leaves(in: mount.host).compactMap { field in
            guard let raw = field.identifier?.rawValue, raw.hasPrefix(Self.rowPrefix),
                  field.window === mount.window, field.enclosingScrollView === scroll,
                  !field.isHiddenOrHasHiddenAncestor,
                  positiveArea(field.bounds.intersection(field.visibleRect)),
                  positiveArea(field.convert(field.bounds, to: clip).intersection(clip.bounds)) else { return nil }
            return String(raw.dropFirst(Self.rowPrefix.count))
        })
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }

    private func leaves(in view: NSView) -> [NSTextField] {
        if let field = view as? NSTextField { return [field] }
        return view.subviews.flatMap { leaves(in: $0) }
    }

    private func positiveArea(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width > 0 && rect.height > 0
            && rect.minX.isFinite && rect.minY.isFinite
            && rect.maxX.isFinite && rect.maxY.isFinite
    }

    private struct FixtureContent: View {
        let measurement: PassiveChatViewportMeasurement
        let eager: Bool
        let ids = (0..<12).flatMap { ["u\($0)", "a\($0)"] }

        var body: some View {
            ScrollView {
                ChatFeedStackLayout.make(
                    usesEagerStack: eager, viewportHeight: NativePassiveChatViewportMeasurementTests.viewportHeight,
                    loadingIndicator: { EmptyView() },
                    rows: {
                        ForEach(ids, id: \.self) { id in
                            FixtureRow(id: id)
                                .frame(width: 240, height: 32)
                                .id(id)
                                .background(
                                    PassiveChatViewportMarker(measurement: measurement, rowID: id)
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                )
                        }
                    }
                )
                .background(
                    PassiveChatViewportMarker(measurement: measurement)
                        .allowsHitTesting(false).accessibilityHidden(true)
                )
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
        }
    }

    private struct FixtureRow: NSViewRepresentable {
        let id: String

        func makeNSView(context: Context) -> NSTextField {
            let field = NSTextField(labelWithString: "Synthetic row " + id)
            field.identifier = NSUserInterfaceItemIdentifier(
                NativePassiveChatViewportMeasurementTests.rowPrefix + id)
            return field
        }

        func updateNSView(_ nsView: NSTextField, context: Context) {
            nsView.stringValue = "Synthetic row " + id
            nsView.identifier = NSUserInterfaceItemIdentifier(
                NativePassiveChatViewportMeasurementTests.rowPrefix + id)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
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

        init<V: View>(_ root: V, index: Int) {
            let frame = NSRect(x: -20_000 - CGFloat(index) * 500, y: -20_000,
                               width: 320, height: NativePassiveChatViewportMeasurementTests.viewportHeight)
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
