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
        for total in [20, 200, 4_000] {
            var before: [Double] = [], after: [Double] = []
            for round in 1...3 {
                var baseline: Sample?, candidate: Sample?
                for trim in round.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let sample = try await measure(total: total, candidate: trim,
                        token: total * 10 + round * 2 + (trim ? 1 : 0), drawsToScreen: true, tailMode: .settle)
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
                    ScrollViewReader { proxy in
                        ChatScrollPresentationMount { mountID in
                            feedRoot(opening, mountID: mountID)
                                .onAppear {
                                    fixture.handle.activatePresentation(owner: fixture.nativeOwner, mountID: mountID)
                                    fixture.tailProbe?.mount(proxy: proxy, mountID: mountID,
                                        latestID: { fixture.opening?.feed.messages.last?.id },
                                        sourceIsCurrent: {
                                            fixture.store.currentSessionID?.utf8.elementsEqual(fixture.owner.chatID.utf8) == true
                                                && fixture.opening?.ticket == opening.ticket
                                        })
                                }
                                .onDisappear {
                                    fixture.tailProbe?.leave(mountID: mountID)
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
                        separator: { WorkedTimeSeparator(label: $0, appearance: .init(theme: Self.theme, language: .english)) },
                        row: { message, pairIndex in
                            MessageRow(message: message, projectRoot: fixture.root.path, sessionID: fixture.owner.chatID,
                                pairIndex: pairIndex, theme: Self.theme,
                                appearance: .init(theme: Self.theme, language: .english))
                        })
                    Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                })
        }
        private static let theme: AppTheme = .paper
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    struct Geometry {
        let visibleIDs: [String]
        let latestY: CGFloat
        let latestHeight: CGFloat
        let pixel: CGFloat
        let tailGap: CGFloat
        let receipt: PassiveChatScrollReceipt
        let boundTickets: Int
        let latestTicketBound: Bool
    }

    struct Sample {
        let draw: Duration?
        let geometry: Geometry
    }

    func measure(total: Int, candidate: Bool, token: Int, drawsToScreen: Bool,
                 tailMode: NativePassiveRootTailMode? = nil) async throws -> Sample {
        if drawsToScreen {
            try #require(ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_ROOT_REAL_DRAW"] == "1"
                         && tailMode == .settle, "Screen draw requires explicit opt-in and the same real tail schedule")
        }
        let fixture = try Fixture(total: total, candidate: candidate, token: token, tailMode: tailMode)
        defer { fixture.close() }
        let host = NSHostingView(rootView: Content(fixture: fixture))
        let screens = NSScreen.screens
        let right = try #require(screens.map { $0.frame.maxX }.max())
        let previousKey = NSApp.keyWindow
        let frame = CGRect(origin: CGPoint(x: right + 2_000, y: 2_000), size: Self.viewportSize)
        let window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.isRestorable = false
        window.isExcludedFromWindowsMenu = true; window.ignoresMouseEvents = true
        window.animationBehavior = .none
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        if drawsToScreen {
            let screen = try #require(NSScreen.main)
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20))
            window.showPassiveTestWindow()
        } else {
            window.setFrameOrigin(frame.origin)
            try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) })
            window.orderBack(nil)
            try #require(screens.allSatisfy { !$0.frame.intersects(window.frame) }
                         && !window.isKeyWindow && !window.isMainWindow && NSApp.keyWindow === previousKey)
        }
        let mountedBy = ContinuousClock.now + .seconds(4)
        while fixture.button == nil && ContinuousClock.now < mountedBy {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(4))
        }
        let button = try #require(fixture.button)
        try #require(fixture.timing.snapshot().status == .idle && fixture.opening == nil)
        let widthStats = tailMode == nil ? NativePassiveRootWidthStats.baseline(total: total, drawsToScreen: drawsToScreen) : nil
        button.trigger()
        let opening = try #require(fixture.opening)
        // A real screen draw may occur synchronously during the trigger.
        // The offscreen control must still have no sample at this point.
        if !drawsToScreen { try #require(fixture.timing.snapshot().samples == 0) }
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
        let requiresTail = drawsToScreen || fixture.tailProbe?.mode == .settle
        var prior: Geometry?
        repeat {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if let probe = fixture.tailProbe, probe.needsOnePixelCancellation,
               let last = textViews(in: host).first(where: { prose($0) == opening.feed.messages.last?.content }),
               let scroll = last.enclosingScrollView {
                try probe.cancelAtOnePixel(scroll: scroll, window: window)
            }
            let reading = fixture.timing.snapshot()
            if let current = geometry(fixture, opening: opening, in: host, window: window, requiresPhysicalTail: requiresTail),
               let previous = prior,
               current.receipt == previous.receipt, current.visibleIDs == previous.visibleIDs,
               abs(current.latestY - previous.latestY) < current.pixel,
               abs(current.latestHeight - previous.latestHeight) < current.pixel,
               abs(current.tailGap - previous.tailGap) < current.pixel,
               fixture.tailProbe?.finished ?? true {
                try fixture.tailProbe?.verify(tailGap: current.tailGap, pixel: current.pixel)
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
            prior = geometry(fixture, opening: opening, in: host, window: window, requiresPhysicalTail: requiresTail)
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
        guard frame.minY.isFinite, frame.height.isFinite, frame.height > 0,
              last.renderPoolKey?.appTheme == Self.theme else { return nil }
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
