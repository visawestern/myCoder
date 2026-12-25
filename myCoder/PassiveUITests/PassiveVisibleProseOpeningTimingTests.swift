import Foundation
import AppKit
import Testing
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Passive visible native prose opening receipt")
struct PassiveVisibleProseOpeningTimingTests {
    @Test("Default diagnostic off creates no intent, attempt or sample")
    func disabledByDefault() {
        let timing = PassiveVisibleProseOpeningTiming()
        let now = ContinuousClock().now
        let request = timing.begin(chatID: "chat", now: now)
        #expect(request == nil && !timing.hasPendingIntent)
        let result = timing.snapshot(now: now)
        #expect(result.status == .idle && result.attempts == 0 && result.samples == 0)
    }

    @Test("First exact scene draw settles once and stale recycled ticket cannot sample again")
    func oneShotOwnerAndReuse() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock().now
        let scene = UUID()
        let owner = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "chat", displayGeneration: UUID())
        let firstIntent = timing.begin(chatID: "chat", now: now)
        let firstBinding = timing.bind(owner: owner, projectRoot: "/synthetic", now: now)
        let first = try #require(firstBinding)
        #expect(first.intentID == firstIntent)
        let row = PassiveVisibleProseOpeningTiming.RowTicket(opening: first, display: owner, displayProjectRoot: "/synthetic", messageID: "row")
        let alien = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "chat", displayGeneration: owner.displayGeneration)
        let alienTicket = PassiveVisibleProseOpeningTiming.Ticket(intentID: first.intentID, owner: alien,
                                                               projectRoot: "/synthetic")
        let wrong = PassiveVisibleProseOpeningTiming.RowTicket(opening: alienTicket, display: alien, displayProjectRoot: "/synthetic", messageID: "row")
        #expect(!timing.accepts(wrong, now: now))
        let rejected = timing.recordVisibleProse(wrong, now: now)
        #expect(!rejected)
        let settled = timing.recordVisibleProse(row, now: now.advanced(by: .milliseconds(7)))
        #expect(settled)
        let repeated = timing.recordVisibleProse(row, now: now.advanced(by: .milliseconds(8)))
        #expect(!repeated)
        let result = timing.snapshot(now: now)
        #expect(result.attempts == 1 && result.samples == 1 && result.status == .recorded)
        #expect(result.lastSuccessfulElapsed == .milliseconds(7))

        // Native view reused for the same chat still has an old nonce; only
        // the actual new opening's bound owner can accept a visible draw.
        let secondIntent = timing.begin(chatID: "chat", now: now)
        let secondBinding = timing.bind(owner: owner, projectRoot: "/synthetic", now: now)
        let second = try #require(secondBinding)
        #expect(second.intentID == secondIntent && second.intentID != first.intentID)
        #expect(!timing.accepts(row, now: now))
        timing.cancel(intentID: first.intentID)
        let next = PassiveVisibleProseOpeningTiming.RowTicket(opening: second, display: owner, displayProjectRoot: "/synthetic", messageID: "row")
        #expect(timing.accepts(next, now: now))
        let secondDraw = timing.recordVisibleProse(next, now: now.advanced(by: .milliseconds(3)))
        #expect(secondDraw)
        #expect(timing.snapshot(now: now).samples == 2)
    }

    @Test("Unowned initial draw cannot be counted later; independent real display must remain exact")
    func actualDisplayFence() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock().now
        let scene = UUID()
        let openingOwner = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "chat", displayGeneration: UUID())
        let actual = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "chat", displayGeneration: UUID())
        _ = timing.begin(chatID: "chat", now: now)
        let firstBinding = timing.bind(owner: openingOwner, projectRoot: "/A", now: now)
        let first = try #require(firstBinding)
        let unknown = PassiveVisibleProseOpeningTiming.RowTicket(
            opening: first, display: nil, displayProjectRoot: nil, messageID: "row")
        #expect(timing.accepts(unknown, now: now))
        let denied = timing.recordVisibleProse(unknown, now: now)
        #expect(!denied)
        #expect(timing.snapshot(now: now).status == .unverifiedDraw && timing.snapshot(now: now).samples == 0)
        let delayed = PassiveVisibleProseOpeningTiming.RowTicket(
            opening: first, display: actual, displayProjectRoot: "/A", messageID: "row")
        #expect(!timing.accepts(delayed, now: now))
        _ = timing.begin(chatID: "chat", now: now)
        let nextBinding = timing.bind(owner: openingOwner, projectRoot: "/A", now: now)
        let next = try #require(nextBinding)
        let valid = PassiveVisibleProseOpeningTiming.RowTicket(
            opening: next, display: actual, displayProjectRoot: "/A", messageID: "row")
        #expect(timing.accepts(valid, now: now))
        let remounted = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "chat", displayGeneration: UUID())
        let stale = PassiveVisibleProseOpeningTiming.RowTicket(
            opening: next, display: remounted, displayProjectRoot: "/A", messageID: "row")
        #expect(!timing.accepts(stale, now: now))
        #expect(timing.snapshot(now: now).status == .cancelled)
        #expect(!timing.accepts(valid, now: now))
    }

    @Test("Selection change, root rebind and exact 30-second timeout produce no sample")
    func cancellationAndDeadline() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock().now
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "chat", displayGeneration: UUID())
        _ = timing.begin(chatID: "chat", now: now)
        let initial = timing.bind(owner: owner, projectRoot: "/A", now: now)
        let first = try #require(initial)
        timing.cancelUnlessTarget("other")
        timing.cancelUnlessTarget("chat")
        let row = PassiveVisibleProseOpeningTiming.RowTicket(opening: first, display: owner, displayProjectRoot: "/A", messageID: "row")
        #expect(!timing.accepts(row, now: now))
        #expect(timing.snapshot(now: now).status == .cancelled)
        _ = timing.begin(chatID: "chat", now: now)
        _ = timing.bind(owner: owner, projectRoot: "/A", now: now)
        let rebind = timing.bind(owner: owner, projectRoot: "/B", now: now)
        #expect(rebind == nil)
        #expect(timing.snapshot(now: now).status == .cancelled)
        _ = timing.begin(chatID: "chat", now: now)
        let bound = timing.bind(owner: owner, projectRoot: "/A", now: now)
        let third = try #require(bound)
        let current = PassiveVisibleProseOpeningTiming.RowTicket(opening: third, display: owner, displayProjectRoot: "/A", messageID: "row")
        #expect(timing.accepts(current, now: now.advanced(by: .seconds(29))))
        #expect(!timing.accepts(current, now: now.advanced(by: .seconds(30))))
        let result = timing.snapshot(now: now.advanced(by: .seconds(30)))
        #expect(result.status == .timedOut && result.samples == 0 && result.attempts == 3)
        #expect(result.lastSuccessfulElapsed == nil)
    }
}

@MainActor
@Suite("Native prose glyph eligibility, no screen draw", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveVisibleProseGlyphTests {
    @Test("Actual laid-out prose glyph intersects; whitespace and offscreen draw cannot qualify")
    func glyphAndOffscreenRejection() throws {
        let view = PathClickTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 100))
        view.font = NSFont.systemFont(ofSize: 14)
        view.textContainerInset = .zero
        view.string = "Visible synthetic prose"
        let manager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        manager.ensureLayout(for: container)
        let glyph = manager.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: container)
        let origin = view.textContainerOrigin
        let rect = glyph.offsetBy(dx: origin.x, dy: origin.y)
        #expect(PassiveVisibleProseDraw.containsLaidOutProseGlyph(view, visible: rect))
        #expect(!PassiveVisibleProseDraw.containsLaidOutProseGlyph(view,
            visible: NSRect(x: 0, y: 1000, width: 10, height: 10)))
        #expect(!PassiveVisibleProseDraw.containsVisibleGlyph(view, dirtyRect: rect))
        view.string = "    "
        manager.ensureLayout(for: container)
        #expect(!PassiveVisibleProseDraw.containsLaidOutProseGlyph(view, visible: view.bounds))
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock().now
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "synthetic", displayGeneration: UUID())
        _ = timing.begin(chatID: "synthetic", now: now)
        let bound = timing.bind(owner: owner, projectRoot: "/synthetic", now: now)
        let ticket = try #require(bound)
        view.proseTiming = timing
        view.proseTimingTicket = .init(opening: ticket, display: owner, displayProjectRoot: "/synthetic", messageID: "row")
        view.clearProseTiming()
        #expect(view.proseTiming == nil && view.proseTimingTicket == nil)
        #expect(timing.snapshot(now: now).samples == 0)
    }
}
