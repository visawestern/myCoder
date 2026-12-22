import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Positive geometry check: a mounted journal really occupies the area above
/// the production status line, without moving the inert composer sibling.
@MainActor
@Suite("Mounted context assembly journal", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_CONTEXT_GEOMETRY"] == "1"))
struct NativeContextAssemblyOverlayTests {
    @Test("Opening the journal floats its scroll viewport above the composer")
    func journalViewportFloatsWithoutMovingComposer() async throws {
        try NativeMountedQATestHost.requireIsolated()
        let log = ContextAssemblyLogLogic.Log(
            entries: (0..<18).map { index in
                ContextAssemblyLogLogic.Entry(
                    key: "fixture-\(index)", title: "Synthetic step \(index)",
                    request: "Synthetic input", processing: "Synthetic step",
                    status: .done
                )
            },
            isRunning: false, startedAt: nil, finishedAt: nil, summary: "Synthetic journal"
        )
        let collapsed = mount(log, expanded: false, x: -20000)
        let expanded = mount(log, expanded: true, x: -19000)
        defer {
            for window in [collapsed, expanded] {
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }
        }

        let closed = try await waitForLayout(collapsed, needsJournal: false)
        let open = try await waitForLayout(expanded, needsJournal: true)
        #expect(closed.journals.isEmpty, "A collapsed panel must not mount the journal's native scroll viewport")
        let journal = try #require(open.journals.first)
        #expect(open.journals.count == 1)
        #expect(journal.width > 200 && journal.height > 20, "The expanded journal must actually be laid out")
        #expect(journal.height <= 260.5, "The journal keeps its independent height cap")
        #expect(journal.minY >= 0, "The viewport must be inside the test window")
        #expect(journal.maxY < open.status.minY - 1, "The journal opens above the status line, not down into the composer")
        #expect(journal.maxY < open.composer.minY - 1)
        #expect(abs(open.status.minY - closed.status.minY) < 0.5)
        #expect(abs(open.status.height - closed.status.height) < 0.5)
        #expect(abs(open.composer.minY - closed.composer.minY) < 0.5)
        #expect(abs(open.composer.height - closed.composer.height) < 0.5)
    }

    fileprivate enum Marker: String {
        case status = "context-fixture-status"
        case composer = "context-fixture-composer"

        var identifier: NSUserInterfaceItemIdentifier { .init(rawValue: rawValue) }
    }

    fileprivate struct BoundsProbe: NSViewRepresentable {
        let marker: Marker

        func makeNSView(context: Context) -> NSView {
            let view = NSView(frame: .zero)
            view.identifier = marker.identifier
            return view
        }

        func updateNSView(_ nsView: NSView, context: Context) {}

        func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
            guard let width = proposal.width, let height = proposal.height else { return nil }
            return CGSize(width: width, height: height)
        }
    }

    fileprivate struct Geometry: Equatable {
        let status: CGRect
        let composer: CGRect
        let journals: [CGRect]
    }

    private func mount(
        _ log: ContextAssemblyLogLogic.Log, expanded: Bool, x: CGFloat
    ) -> NSWindow {
        _ = NSApplication.shared
        let frame = NSRect(x: x, y: -20000, width: 520, height: 420)
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Color.clear.frame(height: 290)
            ContextAssemblyStatusPanel(log: log, startsExpanded: expanded)
                .background { BoundsProbe(marker: .status) }
            Color.clear.frame(height: 44)
                .background { BoundsProbe(marker: .composer) }
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    fileprivate func waitForLayout(_ window: NSWindow, needsJournal: Bool) async throws -> Geometry {
        let host = try #require(window.contentView)
        let deadline = ContinuousClock.now + .seconds(4)
        var previous: Geometry?
        var consecutiveSamples = 0
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let current = measure(host)
            if let current, !needsJournal || !current.journals.isEmpty {
                consecutiveSamples = current == previous ? consecutiveSamples + 1 : 1
                if consecutiveSamples == 3 { return current }
            } else {
                consecutiveSamples = 0
            }
            previous = current
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        let last = try #require(previous, "The two native bounds probes never appeared")
        try #require(!needsJournal || !last.journals.isEmpty, "The expanded journal did not mount a native viewport")
        try #require(consecutiveSamples == 3, "The native journal geometry did not settle")
        return last
    }

    private func measure(_ host: NSView) -> Geometry? {
        let descendants = allViews(from: host)
        guard let statusView = descendants.first(where: { $0.identifier == Marker.status.identifier }),
              let composerView = descendants.first(where: { $0.identifier == Marker.composer.identifier }) else {
            return nil
        }
        let status = topDownFrame(statusView, in: host)
        let composer = topDownFrame(composerView, in: host)
        guard status.height > 10, composer.height > 40 else { return nil }
        let journals = descendants.compactMap { view -> CGRect? in
            guard let scroll = view as? NSScrollView,
                  scroll.documentView != nil, !scroll.isHiddenOrHasHiddenAncestor else { return nil }
            let frame = topDownFrame(scroll.contentView, in: host)
            return frame.width > 1 && frame.height > 1 ? frame : nil
        }
        return Geometry(status: status, composer: composer, journals: journals)
    }

    private func allViews(from view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { allViews(from: $0) }
    }

    private func topDownFrame(_ view: NSView, in host: NSView) -> CGRect {
        let rect = view.convert(view.bounds, to: host)
        let y = host.isFlipped ? rect.minY - host.bounds.minY : host.bounds.maxY - rect.maxY
        return CGRect(x: rect.minX - host.bounds.minX, y: y, width: rect.width, height: rect.height)
    }
}


/// Separate evidence for the exact visual presentation rendered by the
/// composer, using immutable fixture data. This does not accept the original
/// complete mounted/status-panel or sidebar run.
@MainActor
@Suite("Hosted visual-only context journal", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_HOSTED_VISUAL_GEOMETRY"] == "1"))
struct NativeHostedVisualGeometryTests {
    @Test("Opening the journal floats its scroll viewport above the composer")
    func journalPresentationFloatsWithExplicitAppearance() async throws {
        // Geometry is a distinct visual-only fixture. The broader mounted
        // AppState/sidebar tests still require NativeMountedQATestHost.
        let fixture = try NativeHostedGeometryFixture.requireOwnedRoot()
        let initialFiles = try FileManager.default.subpathsOfDirectory(atPath: fixture.path).sorted()
        let log = ContextAssemblyLogLogic.Log(
            entries: (0..<18).map { index in
                ContextAssemblyLogLogic.Entry(
                    key: "fixture-\(index)", title: "Synthetic step \(index)",
                    request: "Synthetic input", processing: "Synthetic step",
                    status: .done
                )
            },
            isRunning: false, startedAt: nil, finishedAt: nil, summary: "Synthetic journal"
        )
        let collapsed = mount(log, expanded: false, x: -20000)
        let expanded = mount(log, expanded: true, x: -19000)
        defer {
            for window in [collapsed, expanded] {
                window.orderOut(nil)
                window.contentView = nil
                window.close()
            }
        }

        let ruler = NativeContextAssemblyOverlayTests()
        let closed = try await ruler.waitForLayout(collapsed, needsJournal: false)
        let open = try await ruler.waitForLayout(expanded, needsJournal: true)
        #expect(closed.journals.isEmpty, "A collapsed panel must not mount the journal's native scroll viewport")
        let journal = try #require(open.journals.first)
        #expect(open.journals.count == 1)
        #expect(journal.width > 200 && journal.height > 20, "The expanded journal must actually be laid out")
        #expect(journal.height <= 260.5, "The journal keeps its independent height cap")
        #expect(journal.minY >= 0, "The viewport must be inside the test window")
        #expect(journal.maxY < open.status.minY - 1, "The journal opens above the status line, not down into the composer")
        #expect(journal.maxY < open.composer.minY - 1)
        #expect(abs(open.status.minY - closed.status.minY) < 0.5)
        #expect(abs(open.status.height - closed.status.height) < 0.5)
        #expect(abs(open.composer.minY - closed.composer.minY) < 0.5)
        #expect(abs(open.composer.height - closed.composer.height) < 0.5)
        let finalFiles = try FileManager.default.subpathsOfDirectory(atPath: fixture.path).sorted()
        #expect(finalFiles == initialFiles, "The visual test must not leave a fixture entry")
    }

    private func mount(
        _ log: ContextAssemblyLogLogic.Log, expanded: Bool, x: CGFloat
    ) -> NSWindow {
        _ = NSApplication.shared
        let frame = NSRect(x: x, y: -20000, width: 520, height: 420)
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Color.clear.frame(height: 290)
            ContextAssemblyStatusPanel(
                log: log, startsExpanded: expanded,
                appearance: ContextAssemblyAppearance(theme: .dark, language: .english)
            )
                .background { NativeContextAssemblyOverlayTests.BoundsProbe(marker: .status) }
            Color.clear.frame(height: 44)
                .background { NativeContextAssemblyOverlayTests.BoundsProbe(marker: .composer) }
        }
        .frame(width: 520)
        .environment(\.colorScheme, .dark)
        .environment(\.interfaceFontScale, 1)
        .fixedSize(horizontal: false, vertical: true))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

}
