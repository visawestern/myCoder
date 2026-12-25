import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Controlled, already eligible initial-tail fixture. Both variants load the
/// same canonical SQLite tail. The structural variant additionally verifies
/// a current exact persisted span and uses the production passive model.
/// The endpoint is actual clipped TextKit glyph geometry after native
/// layout/display, not the ordinary app's click-to-compositor latency.
@MainActor
@Suite("Passive structural first visible text", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_STRUCTURAL_FIRST_TEXT"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveStructuralFirstFrameTests {
    static let appearance = PassiveRenderAppearance(theme: .paper, language: .english)
    static let viewportHeight: CGFloat = 360
    typealias Window = PassiveChatPresentationWindow

    struct HistoryCase {
        let name: String
        let total: Int
        let longResponse: Bool
        let expectedHidden: Int
    }

    struct Row: Identifiable {
        let id: String
        let text: String
    }

    struct Geometry: Equatable {
        let latestY: CGFloat
        let latestHeight: CGFloat
        let visibleIDs: [String]
        let mountedRows: Int
    }

    private struct Sample {
        let canonicalRows: Int
        let shownRows: Int
        let initialReadMS: Double
        let spanReadMS: Double?
        let preMountMS: Double
        let firstTextMS: Double
        let geometry: Geometry
    }

    @Test("Eager initial tail: same native latest text with a verified structural presentation")
    func compareEligibleEagerInitialTail() async throws {
        try await compareCase(HistoryCase(name: "eager60", total: 60, longResponse: false,
                                          expectedHidden: 40), timedPairs: 5)
    }

    @Test("Short initial tail remains canonical without a second SQL read")
    func shortTailIsUnchanged() async throws {
        try await compareCase(HistoryCase(name: "short11", total: 11, longResponse: false,
                                          expectedHidden: 0), timedPairs: 0)
    }

    @Test("Long unanchored response remains canonical without a second SQL read")
    func unanchoredResponseIsUnchanged() async throws {
        try await compareCase(HistoryCase(name: "long-response", total: 100, longResponse: true,
                                          expectedHidden: 0), timedPairs: 0)
    }

    @Test("Lazy initial tail remains canonical with its explicit native opening placement")
    func lazyTailIsUnchanged() async throws {
        try await compareCase(HistoryCase(name: "lazy4000", total: 4_000, longResponse: false,
                                          expectedHidden: 0), timedPairs: 0)
    }

    private func compareCase(_ history: HistoryCase, timedPairs: Int) async throws {
        try #require(TestRunDetector.isRunningTests)
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let session = UUID().uuidString
        let root = fixtureRoot()
        try seed(history, session: session, root: root, db: db)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let expectedIDs = (max(0, history.total - ChatWindowLogic.initialTail)..<history.total)
            .map { "\(session)-\($0)" }
        var baselineTimes: [Double] = []
        var candidateTimes: [Double] = []
        // Positive fixture: two warmup mounts, then five paired observations.
        // Controls: one pair only, no speed claim. Unique nonexistent render
        // roots partition text/height cache profiles; both arms in each pair
        // render byte-identical fixture text.
        for pair in 0...timedPairs {
            var baseline: Sample?
            var candidate: Sample?
            for useWindow in pair.isMultiple(of: 2) ? [false, true] : [true, false] {
                let sample = try await measure(
                    history: history, session: session, root: fixtureRoot(),
                    db: db, bridge: bridge, expectedIDs: expectedIDs, useWindow: useWindow
                )
                if useWindow { candidate = sample } else { baseline = sample }
            }
            let before = try #require(baseline)
            let after = try #require(candidate)
            try #require(before.canonicalRows == expectedIDs.count && after.canonicalRows == expectedIDs.count)
            try #require(before.shownRows == expectedIDs.count)
            try #require(after.shownRows == expectedIDs.count - history.expectedHidden)
            try #require(before.spanReadMS == nil)
            try #require((after.spanReadMS != nil) == (history.expectedHidden > 0))
            try #require(before.geometry.visibleIDs == after.geometry.visibleIDs)
            try #require(abs(before.geometry.latestY - after.geometry.latestY) <= 1)
            try #require(abs(before.geometry.latestHeight - after.geometry.latestHeight) <= 1)
            if timedPairs == 0 {
                print("P01 structural_first_text control=\(history.name) canonical=\(before.canonicalRows) " +
                      "presented=\(before.shownRows)/\(after.shownRows) " +
                      "mounted=\(before.geometry.mountedRows)/\(after.geometry.mountedRows) candidate_span_ms=not-read")
            } else if pair > 0 {
                baselineTimes.append(before.firstTextMS)
                candidateTimes.append(after.firstTextMS)
                print("P01 structural_first_text case=\(history.name) pair=\(pair) order=\(pair.isMultiple(of: 2) ? "baseline" : "candidate") " +
                      "db_tail_ms=\(before.initialReadMS)/\(after.initialReadMS) " +
                      "candidate_span_ms=\(after.spanReadMS.map(String.init(describing:)) ?? "not-read") " +
                      "pre_mount_ms=\(before.preMountMS)/\(after.preMountMS) " +
                      "first_text_ms=\(before.firstTextMS)/\(after.firstTextMS) " +
                      "canonical=\(before.canonicalRows) presented=\(before.shownRows)/\(after.shownRows) " +
                      "mounted=\(before.geometry.mountedRows)/\(after.geometry.mountedRows)")
            }
        }
        if timedPairs > 0 {
            print("P01 structural_first_text case=\(history.name) paired_samples=\(baselineTimes.count) " +
                  "baseline_median_ms=\(median(baselineTimes)) candidate_median_ms=\(median(candidateTimes)) " +
                  "baseline_raw=\(baselineTimes) candidate_raw=\(candidateTimes)")
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    func fixtureRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-structural-first-text-\(UUID().uuidString)", isDirectory: true)
    }

    func seed(_ history: HistoryCase, session: String, root: URL, db: DatabaseManager,
                      unfinishedLast: Bool = false) throws {
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        try db.inTransaction {
            for index in 0..<history.total {
                let role: String
                if history.longResponse && index >= history.total - 80 {
                    role = "assistant"
                } else if history.longResponse && index == history.total - 81 {
                    role = "user"
                } else {
                    role = index.isMultiple(of: 2) ? "user" : "assistant"
                }
                // Distinct, literal text without file URLs or markup. Errors
                // remain ordinary structurally owned response rows.
                let label = String(format: "%06d", index)
                let body = role == "assistant" && index.isMultiple(of: 7) ? "Synthetic error response" : "Fictional history text"
                try db.insertMessage(id: "\(session)-\(index)", sessionId: session, role: role,
                                     content: "\(body) \(label): sample line for visible viewport.",
                                     isFinished: !unfinishedLast || index != history.total - 1)
            }
        }
    }

    /// - Input: same stored tail and one isolated synthetic appearance root.
    /// - Output: native latest-text observation with SQL and preparation phases.
    /// - What: benchmark the actual receipt/model, not a hard-coded suffix.
    /// - Dependencies: PassiveStructuralSpanReceipt, PassiveChatPresentationWindow.
    private func measure(history: HistoryCase, session: String, root: URL, db: DatabaseManager,
                         bridge: DatabaseBridge, expectedIDs: [String], useWindow: Bool) async throws -> Sample {
        try #require(!FileManager.default.fileExists(atPath: root.path))
        let start = ContinuousClock.now
        let raw = bridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        let initialReadMS = milliseconds(start.duration(to: .now))
        try #require(raw.map(\.id) == expectedIDs)
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        try #require(canonical.messages.map(\.id) == expectedIDs)
        try #require(canonical.separators.allSatisfy { $0 == nil })
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: session, displayGeneration: UUID())
        var presentation = canonical
        var spanReadMS: Double?
        // The candidate is deliberately eager-only. A lazy feed and an
        // unanchored/short tail never pay a second read or hide rows.
        let eager = ChatScrollLogic.usesEagerFeedStack(totalMessageCount: history.total)
        if useWindow, eager, raw.first?.role == .user,
           raw.reversed().lazy.filter({ $0.role == .user }).prefix(Window.structuralRequestLimit + 1).count
                  > Window.structuralRequestLimit {
            let sourceRevision = UUID()
            let capture = try #require(PassiveStructuralSpanReceipt.capture(
                raw: raw, displayed: canonical, owner: owner, projectRoot: root.path,
                revision: sourceRevision, protectedIDs: []
            ))
            // A latest-ten suffix alone does not establish continuity of
            // the canonical prefix we intend to hide. Prove the full tail.
            let anchorCount = raw.lazy.filter { $0.role == .user }.count
            let spanStart = ContinuousClock.now
            let value = try db.readLocalDisplayHistorySpan(sessionID: session, userAnchorCount: anchorCount)
            spanReadMS = milliseconds(spanStart.duration(to: .now))
            let span = try #require(value)
            let receipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
                span: span, requested: capture, current: capture
            ))
            let evidence = try #require(Window.Evidence.validated(
                receipt: receipt, canonical: canonical, owner: owner,
                projectRoot: root.path, sourceRevision: sourceRevision,
                protectedDisplayIDs: [], confirmedBottom: true, searchingOrSeeking: false
            ))
            let window = Window(canonical: canonical, evidence: evidence)
            try #require(window.hiddenPrefixCount == history.expectedHidden)
            presentation = window.presentation(canonical: canonical, owner: owner)
            #expect(presentation.messages.map(\.id) == window.presentedIDs)
        }
        let rows = presentation.messages.map { Row(id: $0.id, text: $0.content) }
        let latest = try #require(rows.last)
        let preMountMS = milliseconds(start.duration(to: .now))
        let placement = eager ? nil : LocalLazyOpeningPlacement(latestText: latest.text)
        let mount = Mount(Content(rows: rows, eager: eager, root: root.path, placement: placement))
        placement?.bind(host: mount.host, window: mount.window)
        defer { mount.close() }
        let deadline = start + .seconds(8)
        var firstTextMS: Double?
        var previous: Geometry?
        var settled: Geometry?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            // Only the same latest-text oracle is on the timed critical path.
            if firstTextMS == nil, latestVisible(latest, in: mount) != nil {
                firstTextMS = milliseconds(start.duration(to: .now))
            }
            if let sample = geometry(rows, latest: latest, mount: mount) {
                if let previous, sample.visibleIDs == previous.visibleIDs,
                   abs(sample.latestY - previous.latestY) <= 0.25,
                   abs(sample.latestHeight - previous.latestHeight) <= 0.25 {
                    settled = sample
                    break
                }
                previous = sample
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        let geometry = try #require(settled, "Latest text needs the same actual native clipped geometry")
        let first = try #require(firstTextMS)
        #expect(geometry.visibleIDs.contains(latest.id))
        #expect(!FileManager.default.fileExists(atPath: root.path))
        return Sample(canonicalRows: raw.count, shownRows: rows.count, initialReadMS: initialReadMS,
                      spanReadMS: spanReadMS, preMountMS: preMountMS, firstTextMS: first, geometry: geometry)
    }

    func latestVisible(_ row: Row, in mount: Mount) -> (PathClickTextView, CGRect, NSScrollView)? {
        let matches = leaves(in: mount.host).filter { $0.textStorage?.string == row.text }
        guard matches.count == 1, let view = matches.first,
              view.window === mount.window, !view.isHiddenOrHasHiddenAncestor,
              let rect = glyphRect(view, text: row.text), let scroll = view.enclosingScrollView,
              scroll.window === mount.window, let document = scroll.documentView,
              positiveArea(document.bounds), positiveArea(scroll.contentView.bounds) else { return nil }
        let clip = scroll.contentView
        let inClip = view.convert(rect, to: clip)
        guard positiveArea(rect.intersection(view.visibleRect)),
              positiveArea(inClip.intersection(clip.bounds)) else { return nil }
        // Same physically bottom-pinned document in both arms, independent
        // of row count. No assertion from estimated lazy row heights alone.
        let visible = document.convert(clip.bounds, from: clip)
        let offset = document.isFlipped ? visible.minY - document.bounds.minY
                                       : document.bounds.maxY - visible.maxY
        let maximum = ChatScrollMath.maxOffset(contentHeight: document.bounds.height, viewportHeight: visible.height)
        guard ChatScrollLogic.isAtPhysicalBottom(offsetY: offset, maxOffsetY: maximum,
                                                 backingScale: mount.window.backingScaleFactor) else { return nil }
        return (view, inClip, scroll)
    }

    func geometry(_ rows: [Row], latest: Row, mount: Mount) -> Geometry? {
        guard let (_, latestRect, scroll) = latestVisible(latest, in: mount) else { return nil }
        let idByText = Dictionary(uniqueKeysWithValues: rows.map { ($0.text, $0.id) })
        let clip = scroll.contentView
        var visible = Set<String>()
        var mounted = Set<String>()
        for view in leaves(in: mount.host) {
            guard let text = view.textStorage?.string, let id = idByText[text],
                  view.window === mount.window, view.enclosingScrollView === scroll else { continue }
            guard mounted.insert(id).inserted else { return nil }
            if !view.isHiddenOrHasHiddenAncestor, let rect = glyphRect(view, text: text),
               positiveArea(rect.intersection(view.visibleRect)),
               positiveArea(view.convert(rect, to: clip).intersection(clip.bounds)) {
                visible.insert(id)
            }
        }
        return Geometry(latestY: latestRect.minY - clip.bounds.minY,
                        latestHeight: latestRect.height, visibleIDs: rows.map(\.id).filter { visible.contains($0) },
                        mountedRows: mounted.count)
    }

    private func glyphRect(_ view: PathClickTextView, text: String) -> CGRect? {
        guard let storage = view.textStorage, storage.string == text, storage.length > 0,
              let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: 0, length: storage.length),
                                         actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let origin = view.textContainerOrigin
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
        return positiveArea(rect) ? rect : nil
    }

    func leaves(in root: NSView) -> [PathClickTextView] {
        if let view = root as? PathClickTextView { return [view] }
        return root.subviews.flatMap { leaves(in: $0) }
    }

    private func positiveArea(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.minX.isFinite && rect.maxX.isFinite && rect.minY.isFinite && rect.maxY.isFinite
            && rect.maxX > rect.minX && rect.maxY > rect.minY
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    /// A test-owned native clip, not the global application's scroll bridge.
    /// The production lazy opening uses a latest-row-ID scroll followed by
    /// deferred placement against the actual document height. Mirror those
    /// phases for the lazy *negative control*, not just a default anchor
    /// which can point into unmaterialized estimates.
    @MainActor
    private final class LocalLazyOpeningPlacement {
        private let latestText: String
        private weak var host: NSView?
        private weak var window: NSWindow?

        init(latestText: String) { self.latestText = latestText }

        func bind(host: NSView, window: NSWindow) {
            self.host = host
            self.window = window
        }

        func pinToBottom() {
            guard let host, let window else { return }
            let views = latestViews(in: host)
            guard views.count == 1, let latest = views.first, latest.window === window,
                  let scroll = latest.enclosingScrollView, scroll.window === window,
                  let document = scroll.documentView else { return }
            // This is the same native clip operation as ChatScrollBridge, on
            // the fixture's own exact scroll view; no global window fallback.
            let clip = scroll.contentView
            let maximum = ChatScrollMath.maxOffset(contentHeight: document.frame.height,
                                                    viewportHeight: clip.bounds.height)
            guard !ChatScrollLogic.isAtPhysicalBottom(offsetY: clip.bounds.origin.y,
                    maxOffsetY: maximum, backingScale: window.backingScaleFactor) else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: maximum))
            scroll.reflectScrolledClipView(clip)
        }

        private func latestViews(in root: NSView) -> [PathClickTextView] {
            if let view = root as? PathClickTextView {
                return view.textStorage?.string == latestText ? [view] : []
            }
            return root.subviews.flatMap { latestViews(in: $0) }
        }
    }

    private struct Content: View {
        let rows: [Row]
        let eager: Bool
        let root: String
        let placement: LocalLazyOpeningPlacement?

        var body: some View {
            Group {
                if let placement {
                    ScrollViewReader { proxy in
                        feed.task {
                            guard let latestID = rows.last?.id else { return }
                            await Task.yield()
                            proxy.scrollTo(latestID, anchor: .bottom)
                            do {
                                // Production jumpToTail: initial row scroll,
                                // then at 0.12 and 0.5 seconds repeat the row
                                // scroll, pinning after each 0.08-second tick.
                                try await Task.sleep(for: .milliseconds(120))
                                proxy.scrollTo(latestID, anchor: .bottom)
                                try await Task.sleep(for: .milliseconds(80))
                                placement.pinToBottom()
                                try await Task.sleep(for: .milliseconds(300))
                                proxy.scrollTo(latestID, anchor: .bottom)
                                try await Task.sleep(for: .milliseconds(80))
                                placement.pinToBottom()
                            } catch is CancellationError {
                                return
                            } catch {
                                return
                            }
                        }
                    }
                } else {
                    feed
                }
            }
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }

        private var feed: some View {
            ScrollView {
                ChatFeedStackLayout.make(
                    usesEagerStack: eager, viewportHeight: NativePassiveStructuralFirstFrameTests.viewportHeight,
                    loadingIndicator: { EmptyView() },
                    rows: {
                        ForEach(rows) { row in
                            SelectableMarkdownTextView(
                                text: row.text, fontSize: 14, projectRoot: root,
                                appearance: NativePassiveStructuralFirstFrameTests.appearance
                            )
                            .frame(width: 500, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .id(row.id)
                        }
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    }
                )
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ content: V) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 640, height: 360)
            host = NSHostingView(rootView: content)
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
