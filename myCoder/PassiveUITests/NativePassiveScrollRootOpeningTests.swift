import AppKit
import Foundation
import SwiftUI
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// A synthetic trigger through the actual ordinary passive scroll root,
/// local SQLite opening read and actual message rows. No application state,
/// sidebar selection, provider, active callbacks or account are instantiated.
/// Offscreen glyph layout is a negative control, never a first screen draw.
@MainActor
@Suite("Ordinary passive scroll-root opening", .serialized, .timeLimit(.minutes(3)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveScrollRootOpeningTests {
    private static let theme: AppTheme = .paper
    private static let viewportSize = CGSize(width: 640, height: 360)

    @Test("Actual clipped ordinary-root prose and exact ticket cannot record an offscreen draw")
    func offscreenRootRejectsScreenSample() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let previousTheme = Color.mimo.appThemeNow
        Color.mimo.setTheme(Self.theme)
        defer { Color.mimo.setTheme(previousTheme) }
        for total in [20, 200, 4_000] {
            _ = try await measure(total: total, candidate: true, token: total,
                                  drawsToScreen: false)
        }
    }

    /// Explicitly opted in after a separate decision to display the fixture.
    /// The test never activates the app or asks the native window for focus.
    @Test("Optional native-screen draw: synthetic trigger to first prose and settled tail",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_ROOT_REAL_DRAW"] == "1"))
    func nativeScreenDraw() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(NSScreen.main != nil)
        let previousTheme = Color.mimo.appThemeNow
        Color.mimo.setTheme(Self.theme)
        defer { Color.mimo.setTheme(previousTheme) }
        for total in [20, 200, 4_000] {
            var before: [Double] = [], after: [Double] = []
            for round in 1...3 {
                var baseline: Sample?, candidate: Sample?
                for trim in round.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let sample = try await measure(total: total, candidate: trim,
                        token: total * 10 + round * 2 + (trim ? 1 : 0), drawsToScreen: true)
                    let elapsed = try #require(sample.draw)
                    if trim { candidate = sample; after.append(milliseconds(elapsed)) }
                    else { baseline = sample; before.append(milliseconds(elapsed)) }
                }
                let a = try #require(baseline), b = try #require(candidate)
                #expect(a.geometry.visibleIDs == b.geometry.visibleIDs)
                #expect(abs(a.geometry.latestY - b.geometry.latestY) < b.geometry.pixel)
                #expect(abs(a.geometry.latestHeight - b.geometry.latestHeight) < b.geometry.pixel)
            }
            print("P01 ordinary_passive_root actual_native_draw total=\(total) pairs=3 " +
                  "baseline_median_ms=\(before.sorted()[1]) candidate_median_ms=\(after.sorted()[1])")
        }
    }

    private struct Opening {
        let started: ContinuousClock.Instant
        let raw: ChatFeedSnapshot
        let feed: ChatFeedSnapshot
        let eager: Bool
        let ticket: PassiveVisibleProseOpeningTiming.Ticket
        let stamp: PassiveEagerRevealAnchorController.Stamp?
    }

    @MainActor
    private final class Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let store: MessageStore
        let root: URL
        let owner: ChatTurnDisplayPolicy.Owner
        let total: Int
        let candidate: Bool
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let ledger = PassiveChatRemountLedger()
        let anchor = PassiveEagerRevealAnchorController()
        let cache: WorkspaceRenderedRowsPresentation
        let handle: PassiveChatScrollHandle
        let nativeOwner = NSObject()
        var button: PrimitiveButtonStyleConfiguration?
        var opening: Opening?

        init(total: Int, candidate: Bool, token: Int) throws {
            self.total = total
            self.candidate = candidate
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-passive-root-\(UUID().uuidString)", isDirectory: true)
            try #require(!FileManager.default.fileExists(atPath: root.path))
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            let chat = UUID().uuidString
            try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
            try db.insertSession(id: chat, projectId: "fixture", title: "Fixture", directory: root.path)
            try db.inTransaction {
                for index in 0..<total {
                    let user = index.isMultiple(of: 2)
                    let prose = "\(user ? "Question" : "Answer") \(String(format: "%06d", index)) sample \(String(format: "%06d", token))"
                    try db.insertMessage(id: "m\(index)", sessionId: chat, role: user ? "user" : "assistant",
                                         content: prose, isFinished: true)
                }
            }
            let sql = try #require(db.db)
            try sql.execute("UPDATE messages SET created_at = rowid")
            try sql.execute("PRAGMA query_only = ON")
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
            let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
            let cache = WorkspaceRenderedRowsPresentation(ownerID: owner.windowID)
            let color = Color.mimo.textPrimary
            let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected history writer") })
            let store = MessageStore(streamingWriter: writer, bridge: bridge, initialRenderAppearance: (color, true))
            store.renderedRows = cache.store
            store.markdownPrewarmProjectRoot = root.path
            store.markdownPrewarmFontSize = 14
            store.markdownPrewarmTextColor = color
            store.markdownPrewarmCodeSettings = CodeDisplaySettings()
            self.db = db; self.bridge = bridge; self.store = store; self.root = root
            self.owner = owner; self.cache = cache
            self.handle = PassiveChatScrollHandle.scene(ownerID: owner.windowID)
        }

        /// The fixture's button is the trigger; the timer starts before the
        /// same real local tail read, not after fixture preparation or layout.
        func open() throws -> Opening {
            let started = ContinuousClock.now
            try #require(timing.begin(chatID: owner.chatID, now: started) != nil)
            store.currentSessionID = owner.chatID
            store.loadingSessionID = owner.chatID
            let openingID = UUID()
            store.openingHistoryID = openingID
            let scope = PassiveFreshOpeningIntent.Scope(owner: owner, projectRoot: root.path,
                hydrationVisitID: store.partsHydrationVisitID, openingID: openingID)
            let facts = PassiveFreshOpeningIntent.Conditions(isLocal: true, hasCachedOrMergedRows: false,
                hasPublishedNonemptyBody: false, hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false)
            var intent = PassiveFreshOpeningIntent()
            let began = intent.begin(scope: scope, previousVisitID: nil, conditions: facts)
            try #require(began)
            let read = store.loadFromDatabase(sessionId: owner.chatID, limit: ChatWindowLogic.initialTail,
                deferNavigator: true, passiveOpening: .init(sessionID: owner.chatID, openingID: openingID,
                                                            hydrationVisitID: scope.hydrationVisitID))
            // Same fixture completion boundary as the existing local source
            // benchmark, not the actual active ChatPanel selection lifecycle.
            store.loadedSessionID = owner.chatID
            store.cancelOpeningHistory()
            let canonical = ChatFeedRenderLogic.snapshot(from: store.messages)
            let eager = store.visibleUsesEagerFeedStack
            try #require(canonical.count == min(total, ChatWindowLogic.initialTail))
            try #require(!store.hasUnsavedHistoryChanges)
            let revision = UUID()
            var presented = canonical
            var stamp: PassiveEagerRevealAnchorController.Stamp?
            if candidate && total == 200 {
                let read = try #require(read)
                let completed = intent.complete(scope: scope, sourceRevision: revision)
                try #require(completed)
                let protected = try #require(store.passiveStructuralProtectedHistoryIDs(
                    sessionID: owner.chatID, visitID: scope.hydrationVisitID))
                let generation = try #require(db.startupReadReceipt)
                let candidateProof = intent.consume(scope: scope, sourceRevision: revision,
                    conditions: facts, eager: eager, databaseGeneration: generation,
                    read: read.read, raw: store.messages, canonical: canonical, protectedRawIDs: protected)
                let proof = try #require(candidateProof)
                let evidence = try #require(PassiveChatPresentationWindow.Evidence.validatedFreshOpening(
                    proof: proof, canonical: canonical, scope: scope, sourceRevision: revision, databaseGeneration: generation))
                let window = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
                presented = window.presentation(canonical: canonical, owner: owner)
                stamp = .init(owner: owner, revision: window.revision, layoutRevision: revision, projectRoot: root.path)
            }
            let ticket = try #require(timing.bind(owner: owner, projectRoot: root.path))
            let result = Opening(started: started, raw: canonical, feed: presented, eager: eager, ticket: ticket, stamp: stamp)
            opening = result
            return result
        }

        func close() {
            timing.cancel()
            store.scheduleMarkdownPrewarm(for: [])
            store.renderedPrewarmTask?.cancel()
            store.cancelOpeningHistory()
            store.currentSessionID = nil
        }
    }

    @MainActor
    private struct TriggerStyle: PrimitiveButtonStyle {
        let fixture: Fixture
        func makeBody(configuration: Configuration) -> some SwiftUI.View {
            configuration.label.onAppear { fixture.button = configuration }
                .onDisappear { fixture.button = nil }
        }
    }

    @MainActor
    private struct Content: SwiftUI.View {
        let fixture: Fixture
        @State private var opening: Opening?
        @State private var viewportHeight: CGFloat = 0

        var body: some SwiftUI.View {
            Group {
                if let opening {
                    ScrollViewReader { _ in
                        ChatScrollPresentationMount { mountID in
                            feedRoot(opening, mountID: mountID)
                                .onAppear {
                                    fixture.handle.activatePresentation(owner: fixture.nativeOwner, mountID: mountID)
                                }
                                .onDisappear {
                                    fixture.handle.deactivatePresentation(owner: fixture.nativeOwner, mountID: mountID)
                                }
                        }
                    }
                } else {
                    Button("Open synthetic saved history") {
                        do { opening = try fixture.open() }
                        catch { Issue.record("Synthetic ordinary root opening failed: \(error)") }
                    }
                    .buttonStyle(TriggerStyle(fixture: fixture))
                }
            }
            // The blank button and subsequently mounted feed have the same
            // fixed outer viewport; the hosting window must not shrink to
            // the button's intrinsic height before history is published.
            .frame(width: NativePassiveScrollRootOpeningTests.viewportSize.width,
                   height: NativePassiveScrollRootOpeningTests.viewportSize.height)
            .environment(fixture.cache)
            .environment(\.passiveTextPoolOwnerID, fixture.owner.windowID)
            .environment(\.chatExportWindowID, fixture.owner.windowID)
            .environment(\.passiveVisibleProseFixtureTiming, fixture.timing)
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }

        private func feedRoot(_ opening: Opening, mountID: UUID) -> some SwiftUI.View {
            let presentation = ChatScrollPresentationCallbacks(sceneID: fixture.owner.windowID,
                owner: fixture.nativeOwner, mountID: mountID, handle: fixture.handle,
                anchorJumper: { _, _ in }, onScroll: { _ in }, onGeometryChange: {})
            let capture = PassiveChatDisplayCapture(chatID: fixture.owner.chatID, projectRoot: fixture.root.path)
            let scope = PassiveChatRemountLedger.Scope(sceneID: fixture.owner.windowID, chatID: capture.chatID,
                                                        projectRoot: capture.projectRoot)
            return PassiveChatScrollRoot.make(presentation: presentation, ledger: fixture.ledger, scope: scope,
                geometryStamp: opening.stamp, revealController: opening.stamp == nil ? nil : fixture.anchor,
                viewportHeight: $viewportHeight, allowsInitialTailPlacement: true, viewportTransition: { nil },
                onUserScroll: { fixture.timing.cancel(intentID: opening.ticket.intentID) }, onUserScrollSettled: nil) {
                    feedStack(opening, capture: capture)
                }
                .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                    guard let stamp = opening.stamp else { return }
                    DispatchQueue.main.async {
                        _ = fixture.anchor.publishFrames(packets, stamp: stamp, presentedIDs: opening.feed.messages.map(\.id))
                    }
                }
        }

        private func feedStack(_ opening: Opening, capture: PassiveChatDisplayCapture) -> some SwiftUI.View {
            PassiveChatFeedSurface.makeStack(usesEagerStack: opening.eager, viewportHeight: viewportHeight,
                capture: capture, boundOwner: opening.stamp.map { .init(owner: $0.owner, projectRoot: $0.projectRoot) },
                loadingIndicator: { EmptyView() }, rows: {
                    PassiveChatFeedSurface.makeRows(feed: opening.feed, frameStamp: opening.stamp,
                        proseOpeningTicket: opening.ticket, confirmedChatID: { fixture.store.currentSessionID },
                        separator: { WorkedTimeSeparator(label: $0) },
                        row: { message, pairIndex in
                            MessageRow(message: message, projectRoot: fixture.root.path, sessionID: fixture.owner.chatID,
                                pairIndex: pairIndex, theme: Self.theme)
                        })
                    Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                })
        }
        private static let theme: AppTheme = .paper
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct Geometry {
        let visibleIDs: [String]
        let latestY: CGFloat
        let latestHeight: CGFloat
        let pixel: CGFloat
        let tailGap: CGFloat
        let receipt: PassiveChatScrollReceipt
        let boundTickets: Int
        let latestTicketBound: Bool
    }

    private struct Sample {
        let draw: Duration?
        let geometry: Geometry
    }

    private func measure(total: Int, candidate: Bool, token: Int, drawsToScreen: Bool) async throws -> Sample {
        let fixture = try Fixture(total: total, candidate: candidate, token: token)
        defer { fixture.close() }
        let host = NSHostingView(rootView: Content(fixture: fixture))
        let frame = CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: Self.viewportSize)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.isRestorable = false
        window.isExcludedFromWindowsMenu = true; window.ignoresMouseEvents = true
        window.animationBehavior = .none
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        if drawsToScreen {
            let screen = try #require(NSScreen.main)
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20))
            window.orderFront(nil)
        } else {
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        let mountedBy = ContinuousClock.now + .seconds(4)
        while fixture.button == nil && ContinuousClock.now < mountedBy {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(4))
        }
        let button = try #require(fixture.button)
        try #require(fixture.timing.snapshot().status == .idle && fixture.opening == nil)
        let widthStats = NativePassiveRootWidthStats.baseline(total: total, drawsToScreen: drawsToScreen)
        button.trigger()
        let opening = try #require(fixture.opening)
        try #require(fixture.timing.snapshot().samples == 0)
        #expect(opening.feed.count == (candidate && total == 200 ? 20 : min(total, ChatWindowLogic.initialTail)))
        #expect(opening.eager == (total <= 250))
        #expect(fixture.store.messages.map(\.id) == opening.raw.messages.map(\.id))
        let result = try await observe(fixture, opening: opening, host: host, window: window, drawsToScreen: drawsToScreen)
        if let widthStats {
            try NativePassiveRootWidthStats.report(widthStats, total: total, raw: opening.raw.count,
                presented: opening.feed.count, views: textViews(in: host))
        }
        return result
    }

    private func observe(_ fixture: Fixture, opening: Opening, host: NSView, window: NSWindow,
                         drawsToScreen: Bool) async throws -> Sample {
        let deadline = ContinuousClock.now + .seconds(8)
        var prior: Geometry?
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let reading = fixture.timing.snapshot()
            if let current = geometry(fixture, opening: opening, in: host, window: window, requiresPhysicalTail: drawsToScreen),
               let previous = prior,
               current.receipt == previous.receipt, current.visibleIDs == previous.visibleIDs,
               abs(current.latestY - previous.latestY) < current.pixel,
               abs(current.latestHeight - previous.latestHeight) < current.pixel,
               abs(current.tailGap - previous.tailGap) < current.pixel {
                if !drawsToScreen {
                    try #require(current.boundTickets > 0 && current.latestTicketBound,
                                 "The clipped latest row must own its exact current fixture timer ticket")
                    #expect(reading.status == .awaitingProse && reading.samples == 0)
                    #expect(reading.lastSuccessfulElapsed == nil)
                    print("P01 ordinary_passive_root offscreen_negative total=\(fixture.total) raw=\(opening.raw.count) " +
                          "presented=\(opening.feed.count) native_tail_gap_pt=\(current.tailGap) samples=0")
                    return Sample(draw: nil, geometry: current)
                }
                if reading.status != .awaitingProse {
                    try #require(reading.status == .recorded && reading.samples == 1,
                                 "Only an actual native screen draw may settle the timer")
                    let draw = try #require(reading.lastSuccessfulElapsed)
                    print("P01 ordinary_passive_root synthetic_trigger raw=\(opening.raw.count) presented=\(opening.feed.count) " +
                          "native_draw_ms=\(milliseconds(draw)) settled_ms=\(milliseconds(opening.started.duration(to: .now)))")
                    return Sample(draw: draw, geometry: current)
                }
            }
            prior = geometry(fixture, opening: opening, in: host, window: window, requiresPhysicalTail: drawsToScreen)
            try await Task.sleep(for: .milliseconds(4))
        } while ContinuousClock.now < deadline
        NativePassiveRootWidthStats.reportTimeout(total: fixture.total, handle: fixture.handle, timing: fixture.timing)
        throw CocoaError(.coderInvalidValue)
    }

    private func geometry(_ fixture: Fixture, opening: Opening, in host: NSView, window: NSWindow,
                          requiresPhysicalTail: Bool) -> Geometry? {
        let views = textViews(in: host)
        guard let latest = opening.feed.messages.last, let last = views.first(where: { prose($0) == latest.content }),
              let scroll = last.enclosingScrollView, let document = scroll.documentView, scroll.window === window,
              let mapping = ChatScrollPrependMapping(scrollView: scroll),
              let receipt = fixture.handle.attachmentReceipt(),
              fixture.handle.acceptsCurrent(receipt, expectedMapping: mapping),
              clippedGlyph(last, scroll: scroll), window.backingScaleFactor > 0 else { return nil }
        let clip = scroll.contentView
        guard abs(clip.bounds.height - Self.viewportSize.height) < 1 / window.backingScaleFactor else { return nil }
        let visible = document.convert(clip.bounds, from: clip)
        let offset = document.isFlipped ? visible.minY - document.bounds.minY : document.bounds.maxY - visible.maxY
        let maximum = ChatScrollMath.maxOffset(contentHeight: document.bounds.height, viewportHeight: visible.height)
        guard offset.isFinite, maximum.isFinite, visible.height.isFinite, visible.height > 0 else { return nil }
        // The isolated offscreen root deliberately omits ordinary ChatPanel's
        // settled-tail lifecycle. Record its real gap, but require true tail
        // for the separately opted-in native screen measurement.
        if requiresPhysicalTail && !ChatScrollLogic.isAtPhysicalBottom(offsetY: offset, maxOffsetY: maximum,
                                                                       backingScale: window.backingScaleFactor) { return nil }
        let texts = Dictionary(uniqueKeysWithValues: opening.feed.messages.map { ($0.content, $0.id) })
        let ids = Set(views.compactMap { view in
            clippedGlyph(view, scroll: scroll) ? prose(view).flatMap { texts[$0] } : nil
        })
        let frame = last.convert(last.bounds, to: clip)
        guard frame.minY.isFinite, frame.height.isFinite, frame.height > 0 else { return nil }
        let bound = views.filter { view in
            guard clippedGlyph(view, scroll: scroll), view.proseTiming === fixture.timing,
                  let ticket = view.proseTimingTicket,
                  ticket.opening == opening.ticket, let display = ticket.display,
                  display.windowID == fixture.owner.windowID,
                  display.chatID.utf8.elementsEqual(fixture.owner.chatID.utf8),
                  ticket.displayProjectRoot?.utf8.elementsEqual(fixture.root.path.utf8) == true,
                  let id = prose(view).flatMap({ texts[$0] }) else { return false }
            return ticket.messageID.utf8.elementsEqual(id.utf8)
        }
        return Geometry(visibleIDs: opening.feed.messages.map(\.id).filter { ids.contains($0) },
            latestY: frame.minY - clip.bounds.minY, latestHeight: frame.height,
            pixel: 1 / window.backingScaleFactor, tailGap: maximum - offset, receipt: receipt,
            boundTickets: bound.count, latestTicketBound: bound.contains { $0 === last })
    }

    private func clippedGlyph(_ view: PathClickTextView, scroll: NSScrollView) -> Bool {
        guard view.enclosingScrollView === scroll, !view.isHiddenOrHasHiddenAncestor else { return false }
        let rect = view.visibleRect.intersection(view.convert(scroll.contentView.bounds, from: scroll.contentView))
        return PassiveVisibleProseDraw.containsLaidOutProseGlyph(view, visible: rect)
    }

    private func prose(_ view: PathClickTextView) -> String? {
        view.textStorage?.string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func textViews(in root: NSView) -> [PathClickTextView] {
        if let view = root as? PathClickTextView { return [view] }
        return root.subviews.flatMap { textViews(in: $0) }
    }

    private func milliseconds(_ elapsed: Duration) -> Double {
        let value = elapsed.components
        return Double(value.seconds) * 1_000 + Double(value.attoseconds) / 1_000_000_000_000_000
    }
}
