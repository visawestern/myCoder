import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Opt-in production scroll-geometry modifier in a private passive window.
/// No real input, AppState, MessageStore, bridge registration, profile or DB.
/// The only callback writes this fixture's viewport-height binding.
@MainActor
@Suite("Passive scroll signals report native layout before any scroll", .serialized,
       .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveScrollSignalsTests {
    private static let markerID = NSUserInterfaceItemIdentifier("passive-scroll-signals-end")

    @MainActor @Observable
    fileprivate final class Fixture {
        var viewportHeight: CGFloat = 0
        @ObservationIgnored var writes: [CGFloat] = []

        var heightBinding: Binding<CGFloat> {
            Binding(get: { self.viewportHeight }, set: { value in
                self.writes.append(value)
                self.viewportHeight = value
            })
        }
    }

    private struct EndMarker: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            view.identifier = NativePassiveScrollSignalsTests.markerID
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {}
    }

    @MainActor
    private struct Content: View {
        let fixture: Fixture

        var body: some View {
            ScrollView {
                ChatFeedStackLayout.make(
                    usesEagerStack: true, viewportHeight: fixture.viewportHeight,
                    loadingIndicator: { EmptyView() },
                    rows: {
                        ForEach(0..<24, id: \.self) { _ in
                            Color.clear.frame(width: 240, height: 24)
                        }
                        EndMarker().frame(width: 240, height: 1)
                    }
                )
            }
            // Retain the production coordinate-space attachment. Its legacy
            // ChatViewportFrameKey is emitted but has no production consumer;
            // the unconditional layout-height binding below is the contract.
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: fixture.heightBinding))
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
            let frame = NSRect(x: -20_000, y: -20_000, width: 640, height: 360)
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

    private struct Geometry {
        let nativeHeight: CGFloat
        let padding: CGFloat
    }

    @Test("Actual viewport height signal updates the native 20 percent bottom cushion at initial layout")
    func viewportSignalBeforeScroll() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = Fixture()
        try #require(fixture.viewportHeight == 0 && fixture.writes.isEmpty)
        let mount = Mount(Content(fixture: fixture))
        defer { mount.close() }
        // There is no input, scroll proxy, content offset change or scroll
        // bridge registration here. Layout itself must update the binding.
        try #require(!mount.window.canBecomeKey && mount.window.ignoresMouseEvents)
        let result = try await settle(fixture, in: mount)
        #expect(!fixture.writes.isEmpty && fixture.writes.allSatisfy { $0 > 0 })
        #expect(abs(fixture.viewportHeight - result.nativeHeight) <= 1)
        // Independent geometry oracle: at this viewport height the required
        // bottom gap is 20%, not the 20pt minimum for an unmeasured viewport.
        #expect(abs(result.padding - result.nativeHeight * 0.2) <= 1)
        print("P01_NATIVE_SCROLL_SIGNAL viewport=\(result.nativeHeight) padding=\(result.padding)")
    }

    private enum ProbeFailure: Error { case unsettled(String) }

    private func settle(_ fixture: Fixture, in mount: Mount) async throws -> Geometry {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: Geometry?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let observed = geometry(fixture, mount: mount) {
                if let previous, abs(previous.nativeHeight - observed.nativeHeight) <= 0.25,
                   abs(previous.padding - observed.padding) <= 0.25 {
                    return observed
                }
                previous = observed
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw ProbeFailure.unsettled("Actual layout signal did not settle; writes=\(fixture.writes), bound=\(fixture.viewportHeight)")
    }

    private func geometry(_ fixture: Fixture, mount: Mount) -> Geometry? {
        let markers = descendants(in: mount.host).filter { $0.identifier == Self.markerID }
        guard markers.count == 1, let marker = markers.first,
              marker.window === mount.window, !marker.isHiddenOrHasHiddenAncestor,
              marker.bounds.width > 0, marker.bounds.height > 0,
              let scroll = marker.enclosingScrollView, scroll.window === mount.window,
              let document = scroll.documentView, marker.isDescendant(of: document) else { return nil }
        let nativeHeight = scroll.contentView.bounds.height
        let end = marker.convert(marker.bounds, to: document)
        let padding = document.isFlipped
            ? document.bounds.maxY - end.maxY : end.minY - document.bounds.minY
        guard nativeHeight.isFinite, nativeHeight > 100, padding.isFinite,
              abs(fixture.viewportHeight - nativeHeight) <= 1,
              abs(padding - nativeHeight * 0.2) <= 1 else { return nil }
        return Geometry(nativeHeight: nativeHeight, padding: padding)
    }

    private func descendants(in view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants(in: $0) }
    }
}
