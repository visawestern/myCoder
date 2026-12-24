import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Opt-in native component check: the shared production stack geometry and
/// actual selectable text leaves, compared to its original inline stack.
/// No AppState, MessageStore, database, global scroll bridge, input events,
/// user profile, provider or live controls. Visibility is a real clipped
/// TextKit glyph rectangle, not compositor paint or complete chat latency.
@MainActor
@Suite("Passive feed stack native layout", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveFeedStackLayoutTests {
    private static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    private static let viewportHeight: CGFloat = 360

    private struct Row: Identifiable {
        let id: String
        let text: String
    }

    private struct Geometry: Equatable {
        let documentHeight: CGFloat
        let viewportHeight: CGFloat
        let latestGlyphRelativeY: CGFloat
        let latestGlyphHeight: CGFloat
        let visibleIDs: [String]
    }

    @Test("Shared stack preserves the original eager and lazy layout and latest visible text")
    func nativeLayoutMatchesInlineReference() async throws {
        try #require(TestRunDetector.isRunningTests)
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty, "Native offscreen layout needs WindowServer")

        // The original app uses the eager stack for a short feed and the
        // lazy stack for a large one. Use identical fixture text within each
        // reference/shared pair and alternate their mount order. These are
        // geometry checks with absolute timings, NOT a speedup comparison:
        // the second mount may see warm process-level text caches.
        for round in 1...2 {
            for count in [11, 60] {
                let rows = (0..<count).map { index in
                    Row(id: "row-\(index)",
                        text: "Fixture \(round) row \(index) ordinary synthetic sample.")
                }
                let root = FileManager.default.temporaryDirectory
                    .appendingPathComponent("mycoder-feed-stack-\(UUID().uuidString)", isDirectory: true)
                try #require(!FileManager.default.fileExists(atPath: root.path))
                let eager = count == 11
                var reference: Geometry?
                var shared: Geometry?
                for useReference in round == 1 ? [true, false] : [false, true] {
                    let measured = try await observe(
                        rows: rows, eager: eager, useReference: useReference, root: root,
                        round: round
                    )
                    if useReference { reference = measured } else { shared = measured }
                }
                let before = try #require(reference)
                let after = try #require(shared)
                #expect(abs(before.documentHeight - after.documentHeight) <= 1)
                #expect(abs(before.viewportHeight - after.viewportHeight) <= 1)
                #expect(abs(before.latestGlyphRelativeY - after.latestGlyphRelativeY) <= 1)
                #expect(abs(before.latestGlyphHeight - after.latestGlyphHeight) <= 1)
                #expect(before.visibleIDs == after.visibleIDs)
                #expect(!FileManager.default.fileExists(atPath: root.path))
            }
        }
    }

    private func observe(rows: [Row], eager: Bool, useReference: Bool,
                         root: URL, round: Int) async throws -> Geometry {
        let latest = try #require(rows.last)
        let content = FixtureContent(rows: rows, eager: eager, useReference: useReference, root: root.path)
        let start = ContinuousClock.now
        let mount = Mount(content)
        defer { mount.close() }

        // No forced scroll or user event: the fixture uses only the same
        // native initial bottom-anchor role as the ordinary scroll container.
        // If latest text is not actually visible, fail closed.
        let deadline = start + .seconds(5)
        var observed: Geometry?
        var firstVisible: ContinuousClock.Instant?
        var prior: Geometry?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let geometry = observedGeometry(rows: rows, latest: latest, mount: mount) {
                if firstVisible == nil { firstVisible = ContinuousClock.now }
                // Compare settled native geometry rather than a transient
                // lazy height estimate. Two equal positive observations.
                if let prior, equivalentGeometry(geometry, prior, tolerance: 0.25) {
                    observed = geometry
                    break
                }
                prior = geometry
            } else {
                prior = nil
            }
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        let geometry = try #require(observed, "Latest text must be natively visible and geometry settle")
        let first = try #require(firstVisible)
        try #require(geometry.visibleIDs.contains(latest.id))
        print("P01 feed_stack_component round=\(round) rows=\(rows.count) eager=\(eager) " +
              "reference=\(useReference) observed_ms=\(milliseconds(start.duration(to: first))) " +
              "document_height=\(geometry.documentHeight) viewport_height=\(geometry.viewportHeight) " +
              "latest_y=\(geometry.latestGlyphRelativeY) visible_rows=\(geometry.visibleIDs.count)")
        return geometry
    }

    private func equivalentGeometry(_ lhs: Geometry, _ rhs: Geometry, tolerance: CGFloat) -> Bool {
        lhs.visibleIDs == rhs.visibleIDs
            && abs(lhs.documentHeight - rhs.documentHeight) <= tolerance
            && abs(lhs.viewportHeight - rhs.viewportHeight) <= tolerance
            && abs(lhs.latestGlyphRelativeY - rhs.latestGlyphRelativeY) <= tolerance
            && abs(lhs.latestGlyphHeight - rhs.latestGlyphHeight) <= tolerance
    }

    private func observedGeometry(rows: [Row], latest: Row, mount: Mount) -> Geometry? {
        let views = textViews(in: mount.host)
        let latestViews = views.filter { $0.textStorage?.string == latest.text }
        guard latestViews.count == 1, let view = latestViews.first,
              view.window === mount.window, !view.isHiddenOrHasHiddenAncestor,
              let glyph = fullGlyphRect(in: view, expectedText: latest.text),
              let scroll = view.enclosingScrollView, scroll.window === mount.window,
              let document = scroll.documentView, positiveArea(document.bounds),
              positiveArea(scroll.contentView.bounds) else { return nil }

        let clip = scroll.contentView
        let inClip = view.convert(glyph, to: clip)
        guard positiveArea(glyph.intersection(view.visibleRect)),
              positiveArea(inClip.intersection(clip.bounds)) else { return nil }

        let visibleIDs = rows.compactMap { row -> String? in
            let matches = views.filter { $0.textStorage?.string == row.text }
            guard matches.count == 1, let item = matches.first,
                  item.window === mount.window, !item.isHiddenOrHasHiddenAncestor,
                  item.enclosingScrollView === scroll,
                  let itemGlyph = fullGlyphRect(in: item, expectedText: row.text),
                  positiveArea(itemGlyph.intersection(item.visibleRect)),
                  positiveArea(item.convert(itemGlyph, to: clip).intersection(clip.bounds)) else { return nil }
            return row.id
        }
        return Geometry(documentHeight: document.bounds.height, viewportHeight: clip.bounds.height,
                        latestGlyphRelativeY: inClip.minY - clip.bounds.minY,
                        latestGlyphHeight: inClip.height, visibleIDs: visibleIDs)
    }

    private func fullGlyphRect(in view: PathClickTextView, expectedText: String) -> CGRect? {
        guard let storage = view.textStorage, storage.string == expectedText,
              storage.length > 0, let container = view.textContainer,
              let layout = view.layoutManager else { return nil }
        let range = NSRange(location: 0, length: storage.length)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let origin = view.textContainerOrigin
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: origin.x, dy: origin.y)
        return positiveArea(rect) ? rect : nil
    }

    private func textViews(in root: NSView) -> [PathClickTextView] {
        if let view = root as? PathClickTextView { return [view] }
        return root.subviews.flatMap { textViews(in: $0) }
    }

    private func positiveArea(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.minX.isFinite && rect.maxX.isFinite
            && rect.minY.isFinite && rect.maxY.isFinite
            && rect.maxX > rect.minX && rect.maxY > rect.minY
    }

    private func milliseconds(_ value: Duration) -> Double {
        let parts = value.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }

    private struct FixtureContent: View {
        let rows: [Row]
        let eager: Bool
        let useReference: Bool
        let root: String

        var body: some View {
            ScrollView {
                if useReference {
                    inlineReference
                } else {
                    ChatFeedStackLayout.make(
                        usesEagerStack: eager,
                        viewportHeight: NativePassiveFeedStackLayoutTests.viewportHeight,
                        loadingIndicator: { loadingIndicator },
                        rows: { rowContent }
                    )
                }
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }

        // The original two-child hierarchy and modifiers, copied as a
        // test-only geometry reference with exactly the same fixture leaves.
        private var inlineReference: some View {
            Group {
                if eager {
                    VStack(spacing: 16) {
                        loadingIndicator
                        rowContent
                    }
                } else {
                    LazyVStack(spacing: 16) {
                        loadingIndicator
                        rowContent
                    }
                }
            }
            .padding(.top, 16)
            .padding(.bottom, ChatScrollLogic.bottomContentPadding(
                viewportHeight: NativePassiveFeedStackLayoutTests.viewportHeight))
            .coordinateSpace(name: ChatScrollSpace.content)
        }

        @ViewBuilder
        private var loadingIndicator: some View {
            if eager {
                Color.clear.frame(height: 12)
            }
        }

        @ViewBuilder
        private var rowContent: some View {
            ForEach(rows) { row in
                SelectableMarkdownTextView(
                    text: row.text, fontSize: 14, projectRoot: root,
                    appearance: NativePassiveFeedStackLayoutTests.appearance
                )
                .frame(width: 500, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .id(row.id)
            }
            Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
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
}
