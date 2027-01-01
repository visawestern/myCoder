import AppKit
import Foundation
import SwiftUI
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Cold component measurement: actual local tail read, same-read first-body
/// policy, production feed builders and ordinary MessageRows through native
/// clipped TextKit layout. The selected ChatPanel lifecycle is deliberately
/// not mounted: no application routing, Git, remote, tool, account or focus.
/// These are SQL-to-layout-visible glyph durations, NOT a compositor frame,
/// sidebar click-to-visible measurement or a general chat opening result.
@MainActor
@Suite("Passive ordinary opening native component benchmark", .serialized, .timeLimit(.minutes(2)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_ORDINARY_OPENING"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveOrdinaryOpeningBenchmarkTests {
    private static let viewportHeight: CGFloat = 360
    private static let theme: AppTheme = .paper
    private struct Geometry {
        let visibleProseIDs: [String]
        let latestRelativeY: CGFloat
        let latestHeight: CGFloat
        let mountedProseRows: Int
        let backingScale: CGFloat
    }

    private struct Sample {
        let total: Int
        let presented: Int
        let raw: Int
        let eager: Bool
        let first: Duration
        let geometry: Geometry
    }

    @Test("Real local source and ordinary MessageRow first visible glyph: short control, eager trim, bounded lazy trim")
    func sourceToFirstVisibleGlyph() async throws {
        try #require(TestRunDetector.isRunningTests)
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)

        for total in [20, 200, 4_000] {
            var baseline: [Double] = []
            var candidate: [Double] = []
            for round in 1...3 {
                var before: Sample?
                var after: Sample?
                for useCandidate in round.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let sample = try await measure(total: total, candidate: useCandidate, round: round)
                    if useCandidate {
                        after = sample
                        candidate.append(milliseconds(sample.first))
                    } else {
                        before = sample
                        baseline.append(milliseconds(sample.first))
                    }
                }
                let full = try #require(before)
                let selected = try #require(after)
                compare(full, selected)
            }
            print("P01 ordinary_opening_component total=\(total) pairs=3 " +
                  "baseline_median_ms=\(median(baseline)) candidate_median_ms=\(median(candidate))")
        }
    }

    /// - Input: the two independently cold loads of the same persisted workload shape.
    /// - Output: equal final native visible prose and expected actual first-body policy.
    /// - What: 20 rows are the unchanged control; both the eligible eager 200-row
    ///   and bounded-lazy 4,000-row sources must retain raw60 and present the proved latest20.
    /// - Dependencies: production eager threshold, exact native geometry.
    private func compare(_ full: Sample, _ selected: Sample) {
        #expect(full.total == selected.total && full.raw == selected.raw && full.eager == selected.eager)
        #expect(full.presented == min(full.total, ChatWindowLogic.initialTail))
        #expect(full.eager == (full.total <= 250))
        #expect(selected.presented == (full.total > 20 ? 20 : full.presented))
        #expect(full.geometry.visibleProseIDs == selected.geometry.visibleProseIDs)
        let pixel = 1 / selected.geometry.backingScale
        #expect(abs(full.geometry.latestRelativeY - selected.geometry.latestRelativeY) < pixel)
        #expect(abs(full.geometry.latestHeight - selected.geometry.latestHeight) < pixel)
        if full.total == 200 {
            #expect(selected.geometry.mountedProseRows < full.geometry.mountedProseRows)
        }
    }

    @MainActor
    private struct SourceFixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let store: MessageStore
        let cache: WorkspaceRenderedRowsPresentation
        let owner: ChatTurnDisplayPolicy.Owner
        let root: URL
        let scope: PassiveFreshOpeningIntent.Scope
        let request: PassiveLocalOpeningReadRequest
        let sourceRevision: UUID

        init(total: Int, token: Int) throws {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-opening-component-\(UUID().uuidString)", isDirectory: true)
            try #require(!FileManager.default.fileExists(atPath: root.path))
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let session = UUID().uuidString
            try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
            try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
            try db.inTransaction {
                for index in 0..<total {
                    let user = index.isMultiple(of: 2)
                    let kind = user ? "Question" : "Answer"
                    // Equal-size plain prose, distinct actual render keys in
                    // every sample, no content path, link, part or tool data.
                    let text = "\(kind) \(String(format: "%06d", index)) sample \(String(format: "%06d", token))"
                    try db.insertMessage(id: "m\(index)", sessionId: session,
                        role: user ? "user" : "assistant", content: text, isFinished: true)
                }
            }
            let sql = try #require(db.db)
            try sql.execute("UPDATE messages SET created_at = rowid")
            try sql.execute("PRAGMA query_only = ON")
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
            let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: session, displayGeneration: UUID())
            let cache = WorkspaceRenderedRowsPresentation(ownerID: owner.windowID)
            let color = PassiveRenderAppearance(theme: .paper, language: .english).color(\.textPrimary)
            let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic history writer") })
            let store = MessageStore(streamingWriter: writer, bridge: bridge,
                initialRenderAppearance: (color, true))
            store.renderedRows = cache.store
            store.markdownPrewarmProjectRoot = root.path
            store.markdownPrewarmFontSize = 14
            store.markdownPrewarmTextColor = color
            store.markdownPrewarmCodeSettings = CodeDisplaySettings()
            store.markdownPrewarmAppTheme = .paper
            store.currentSessionID = session
            store.loadingSessionID = session
            let openingID = UUID()
            store.openingHistoryID = openingID
            let scope = PassiveFreshOpeningIntent.Scope(owner: owner, projectRoot: root.path,
                hydrationVisitID: store.partsHydrationVisitID, openingID: openingID)
            self.root = root
            self.db = db
            self.bridge = bridge
            self.owner = owner
            self.cache = cache
            self.store = store
            self.scope = scope
            self.request = .init(sessionID: session, openingID: openingID, hydrationVisitID: scope.hydrationVisitID)
            self.sourceRevision = UUID()
        }
        func close() {
            store.scheduleMarkdownPrewarm(for: [])
            store.renderedPrewarmTask?.cancel()
            store.cancelOpeningHistory()
            store.currentSessionID = nil
        }
    }

    /// - Input: one fresh in-memory source fixture and whether real fresh-view proof is used.
    /// - Output: the ordinary canonical snapshot and its exact passive first body.
    /// - What: both modes run the same actual history read; candidate only
    ///   consumes the same-read proof through production eager or bounded-lazy admission.
    /// - Dependencies: MessageStore, PassiveFreshOpeningIntent, PassiveChatPresentationWindow.
    private func firstBody(_ fixture: SourceFixture, total: Int, candidate: Bool)
        throws -> (canonical: ChatFeedSnapshot, presented: ChatFeedSnapshot, read: Duration, eager: Bool, start: ContinuousClock.Instant) {
        let facts = PassiveFreshOpeningIntent.Conditions(isLocal: true, hasCachedOrMergedRows: false,
            hasPublishedNonemptyBody: false, hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false)
        var intent = PassiveFreshOpeningIntent()
        let began = intent.begin(scope: fixture.scope, previousVisitID: nil, conditions: facts)
        try #require(began)
        let start = ContinuousClock.now
        let opened = fixture.store.loadFromDatabase(sessionId: fixture.owner.chatID,
            limit: ChatWindowLogic.initialTail, deferNavigator: true, passiveOpening: fixture.request)
        let read = start.duration(to: .now)
        // Mark the fixture's completed local opening, as the ordinary
        // selection owner does after the real load. No selected panel exists.
        fixture.store.loadedSessionID = fixture.owner.chatID
        fixture.store.cancelOpeningHistory()
        let raw = fixture.store.messages
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let eager = fixture.store.visibleUsesEagerFeedStack
        try #require(raw.count == min(total, ChatWindowLogic.initialTail) && canonical.count == raw.count)
        try #require(InterruptedTurnRepairLogic.changedIDs(in: raw).isEmpty && !fixture.store.hasUnsavedHistoryChanges)
        let result = try #require(opened)
        let generation = try #require(fixture.db.startupReadReceipt)
        let witness = try #require(result.read.witness)
        try #require(result.request == fixture.request && result.totalMessageCount == total
                     && witness.databaseGeneration == generation
                     && result.read.messages.map(\.id) == raw.map(\.id))
        try #require(eager == (total <= 250))
        if eager {
            #expect(!result.isBoundedLazyOpening && result.storageEpoch == nil)
        } else {
            // The current large-chat contract returns the same-read raw60 receipt,
            // not nil. Both arms must obtain it; only the candidate consumes it.
            let epoch = try #require(fixture.store.passiveOpeningStorageEpoch)
            try #require(result.isBoundedLazyOpening && result.storageEpoch == epoch)
        }
        var presented = canonical
        if candidate {
            let completed = intent.complete(scope: fixture.scope, sourceRevision: fixture.sourceRevision)
            try #require(completed)
            let protected = try #require(fixture.store.passiveStructuralProtectedHistoryIDs(
                sessionID: fixture.owner.chatID, visitID: fixture.scope.hydrationVisitID))
            let proof: PassiveFreshOpeningIntent.Proof?
            if eager {
                proof = intent.consume(scope: fixture.scope, sourceRevision: fixture.sourceRevision,
                    conditions: facts, eager: true, databaseGeneration: generation,
                    read: result.read, raw: raw, canonical: canonical, protectedRawIDs: protected)
            } else {
                // Same production one-shot bounded-lazy admission and current
                // storage epoch as ChatPanelView, without mounting AppState.
                proof = intent.consumeLazy(scope: fixture.scope, sourceRevision: fixture.sourceRevision,
                    conditions: facts, databaseGeneration: generation, result: result,
                    currentEpoch: fixture.store.passiveOpeningStorageEpoch,
                    raw: raw, canonical: canonical, protectedRawIDs: protected)
            }
            if total > 20 {
                let exact = try #require(proof)
                #expect(exact.coverage.latestUserAnchors.count == 10)
                #expect(exact.coverage.hiddenRawIDs == raw.dropLast(20).map(\.id))
                #expect(exact.coverage.hiddenDisplayedIDs == canonical.messages.dropLast(20).map(\.id))
                let evidence = try #require(PassiveChatPresentationWindow.Evidence.validatedFreshOpening(
                    proof: exact, canonical: canonical, scope: fixture.scope,
                    sourceRevision: fixture.sourceRevision, databaseGeneration: generation))
                let window = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
                try #require(window.hasHiddenCanonicalRows)
                presented = window.presentation(canonical: canonical, owner: fixture.owner)
                try #require(presented.messages.map(\.id) == canonical.messages.suffix(20).map(\.id))
            } else {
                #expect(proof == nil)
            }
        }
        return (canonical, presented, read, eager, start)
    }

    private func measure(total: Int, candidate: Bool, round: Int) async throws -> Sample {
        let token = total * 10 + round * 2 + (candidate ? 1 : 0)
        let fixture = try SourceFixture(total: total, token: token)
        defer { fixture.close() }
        let body = try firstBody(fixture, total: total, candidate: candidate)
        let projectionReady = body.start.duration(to: .now)
        let latest = try #require(body.presented.messages.last)
        let mount = try Mount(Content(feed: body.presented, eager: body.eager, owner: fixture.owner,
            projectRoot: fixture.root.path, cache: fixture.cache))
        defer { mount.close() }
        let timing = try await observeLatest(latest, feed: body.presented, mount: mount, start: body.start)
        try checkSavedCoverage(fixture, canonical: body.canonical, presented: body.presented)
        #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
        print("P01 opening_component round=\(round) total=\(total) candidate=\(candidate) eager=\(body.eager) " +
              "raw=\(body.canonical.count) presented=\(body.presented.count) " +
              "read_ms=\(milliseconds(body.read)) projection_ready_ms=\(milliseconds(projectionReady)) " +
              "first_latest_glyph_ms=\(milliseconds(timing.first)) settled_ms=\(milliseconds(timing.settled)) " +
              "mounted_prose=\(timing.geometry.mountedProseRows) visible_prose=\(timing.geometry.visibleProseIDs.count)")
        return Sample(total: total, presented: body.presented.count, raw: body.canonical.count,
            eager: body.eager, first: timing.first, geometry: timing.geometry)
    }

    /// - Input: the actual same fixture source, retained canonical feed and first body.
    /// - Output: exact latest-ten group boundary and original action/menu eligibility.
    /// - What: verify independently AFTER timing, so this extra proof doesn't
    ///   warm the timed source read. Passive trim never changes the store.
    /// - Dependencies: real SavedHistory source, canonical row capabilities.
    private func checkSavedCoverage(_ fixture: SourceFixture, canonical: ChatFeedSnapshot,
                                    presented: ChatFeedSnapshot) throws {
        let scope = PassiveVisualHistoryScope(owner: fixture.owner, projectRoot: fixture.root.path,
            sessionDirectory: fixture.root.path, hydrationVisitID: fixture.scope.hydrationVisitID,
            sourceRevision: fixture.sourceRevision)
        let source = PassiveVisualHistorySource(sceneID: fixture.owner.windowID, bridge: fixture.bridge)
        let opened = try source.open(scope: scope)
        let opening = try #require(opened)
        let interval = opening.interval
        let expected = Array(canonical.messages.suffix(20))
        let actual = Array(presented.messages.suffix(20))
        #expect(interval.rowCount == 20 && interval.userAnchors.count == 10)
        #expect(interval.lower?.id == expected.first?.id && interval.upper?.id == expected.last?.id)
        #expect(actual.map(\.id) == expected.map(\.id))
        #expect(actual.map { MessageEditLogic.canEdit($0) } == expected.map { MessageEditLogic.canEdit($0) })
        #expect(actual.map { MessageEditLogic.canResend($0) } == expected.map { MessageEditLogic.canResend($0) })
        #expect(fixture.store.messages.map(\.id) == canonical.messages.map(\.id))
    }

    /// - Input: the actual latest prose row and the real native component window.
    /// - Output: first positive clipped laid-out glyph and separately settled geometry.
    /// - What: no proxy scroll, force layout of text, bitmap or fabricated draw.
    ///   Layout ticks only allow normal AppKit/SwiftUI publication to settle.
    /// - Dependencies: exact text view, owned native clip and no-additional-layout glyph check.
    private func observeLatest(_ latest: Message, feed: ChatFeedSnapshot, mount: Mount,
                               start: ContinuousClock.Instant) async throws
        -> (first: Duration, settled: Duration, geometry: Geometry) {
        let deadline = ContinuousClock.now + .seconds(8)
        var first: Duration?
        var previous: Geometry?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            // Record the first exact latest-only oracle before collecting
            // all mounted/visible-row geometry, whose cost differs by arm.
            if first == nil, latestGlyphAtBottom(latest, mount: mount) {
                first = start.duration(to: .now)
            }
            if first != nil, let observed = geometry(latest, feed: feed, mount: mount) {
                if let previous, equivalent(previous, observed) {
                    return (try #require(first), start.duration(to: .now), observed)
                }
                previous = observed
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        throw CocoaError(.coderInvalidValue)
    }

    /// - Input: exact newest plain prose and its fixture window.
    /// - Output: positive clipped native glyph at the physical initial tail.
    /// - What: stop at the one uniquely seeded latest text; no all-row
    ///   glyph scan before the timed sample. Full parity is collected later.
    /// - Dependencies: actual native subtree and current clip geometry.
    private func latestGlyphAtBottom(_ latest: Message, mount: Mount) -> Bool {
        guard let view = firstTextView(in: mount.host, matching: latest.content),
              let scroll = view.enclosingScrollView, scroll.window === mount.window,
              isPhysicalBottom(scroll, window: mount.window) else { return false }
        return isClippedProseVisible(view, in: scroll, window: mount.window)
    }

    private func firstTextView(in root: NSView, matching text: String) -> PathClickTextView? {
        if let leaf = root as? PathClickTextView, prose(leaf) == text { return leaf }
        for child in root.subviews {
            if let leaf = firstTextView(in: child, matching: text) { return leaf }
        }
        return nil
    }

    /// - Input: actual owned document, clip, window scale.
    /// - Output: whether the native viewport is at the physical tail.
    /// - What: same flipped/unflipped coordinate calculation as passive native
    ///   acceptance; latest visibility alone does not prove initial tail.
    /// - Dependencies: actual NSScrollView geometry and ChatScrollLogic.
    private func isPhysicalBottom(_ scroll: NSScrollView, window: NSWindow) -> Bool {
        guard scroll.window === window, let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        let visible = document.convert(clip.bounds, from: clip)
        guard visible.height > 0, document.bounds.height > 0 else { return false }
        let offset = document.isFlipped ? visible.minY - document.bounds.minY : document.bounds.maxY - visible.maxY
        let maximum = ChatScrollMath.maxOffset(contentHeight: document.bounds.height, viewportHeight: visible.height)
        return ChatScrollLogic.isAtPhysicalBottom(offsetY: offset, maxOffsetY: maximum, backingScale: window.backingScaleFactor)
    }

    private func geometry(_ latest: Message, feed: ChatFeedSnapshot, mount: Mount) -> Geometry? {
        let views = textViews(in: mount.host)
        let latestViews = views.filter { prose($0) == latest.content }
        guard latestViews.count == 1, let view = latestViews.first,
              let scroll = view.enclosingScrollView, scroll.window === mount.window,
              isPhysicalBottom(scroll, window: mount.window),
              isClippedProseVisible(view, in: scroll, window: mount.window) else { return nil }
        let clip = scroll.contentView
        let frame = view.convert(view.bounds, to: clip)
        let rowIDs = Dictionary(uniqueKeysWithValues: feed.messages.map { ($0.content, $0.id) })
        let visible = Set(views.compactMap { item -> String? in
            guard isClippedProseVisible(item, in: scroll, window: mount.window) else { return nil }
            return prose(item).flatMap { rowIDs[$0] }
        })
        guard visible.contains(latest.id), frame.height > 0, frame.minY.isFinite,
              mount.window.backingScaleFactor > 0 else { return nil }
        return Geometry(visibleProseIDs: feed.messages.map(\.id).filter { visible.contains($0) },
            latestRelativeY: frame.minY - clip.bounds.minY, latestHeight: frame.height,
            mountedProseRows: views.filter { prose($0).flatMap { rowIDs[$0] } != nil }.count,
            backingScale: mount.window.backingScaleFactor)
    }

    private func isClippedProseVisible(_ view: PathClickTextView, in scroll: NSScrollView, window: NSWindow) -> Bool {
        guard view.window === window, !view.isHiddenOrHasHiddenAncestor,
              view.enclosingScrollView === scroll else { return false }
        let clip = scroll.contentView
        let visible = view.visibleRect.intersection(view.convert(clip.bounds, from: clip))
        return PassiveVisibleProseDraw.containsLaidOutProseGlyph(view, visible: visible)
    }

    private func prose(_ view: PathClickTextView) -> String? {
        view.textStorage?.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func textViews(in root: NSView) -> [PathClickTextView] {
        if let text = root as? PathClickTextView { return [text] }
        return root.subviews.flatMap { textViews(in: $0) }
    }

    private func equivalent(_ a: Geometry, _ b: Geometry) -> Bool {
        a.visibleProseIDs == b.visibleProseIDs && a.mountedProseRows == b.mountedProseRows
            && abs(a.latestRelativeY - b.latestRelativeY) < 0.25 && abs(a.latestHeight - b.latestHeight) < 0.25
    }

    private func milliseconds(_ duration: Duration) -> Double {
        let value = duration.components
        return Double(value.seconds) * 1_000 + Double(value.attoseconds) / 1_000_000_000_000_000
    }

    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    @MainActor
    private struct Content: SwiftUI.View {
        let feed: ChatFeedSnapshot
        let eager: Bool
        let owner: ChatTurnDisplayPolicy.Owner
        let projectRoot: String
        let cache: WorkspaceRenderedRowsPresentation
        @State private var viewportHeight = NativePassiveOrdinaryOpeningBenchmarkTests.viewportHeight

        var body: some SwiftUI.View {
            ScrollView {
                PassiveChatFeedSurface.makeStack(usesEagerStack: eager, viewportHeight: viewportHeight,
                    capture: .init(chatID: owner.chatID, projectRoot: projectRoot),
                    boundOwner: .init(owner: owner, projectRoot: projectRoot), loadingIndicator: { EmptyView() }, rows: {
                        PassiveChatFeedSurface.makeRows(feed: feed, frameStamp: nil,
                            confirmedChatID: { owner.chatID }, separator: { WorkedTimeSeparator(label: $0,
                                appearance: .init(theme: NativePassiveOrdinaryOpeningBenchmarkTests.theme, language: .english)) },
                            row: { message, pairIndex in
                                MessageRow(message: message, projectRoot: projectRoot, sessionID: owner.chatID,
                                    pairIndex: pairIndex, theme: NativePassiveOrdinaryOpeningBenchmarkTests.theme,
                                    appearance: .init(theme: NativePassiveOrdinaryOpeningBenchmarkTests.theme, language: .english))
                            })
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    })
            }
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight))
            .environment(cache)
            .environment(\.passiveTextPoolOwnerID, owner.windowID)
            .environment(\.chatExportWindowID, owner.windowID)
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: SwiftUI.View>(_ content: V) throws {
            let screens = NSScreen.screens
            let right = try #require(screens.map { $0.frame.maxX }.max())
            let previousKey = NSApp.keyWindow
            let frame = NSRect(x: right + 2_000, y: 2_000, width: 640, height: 360)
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
            do {
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
                window.orderBack(nil)
                try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                             && !window.isKeyWindow && !window.isMainWindow && NSApp.keyWindow === previousKey)
            } catch {
                close()
                throw error
            }
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
