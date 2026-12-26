import Foundation
import AppKit
import Testing
import MyCoderServices
@testable import MyCoderUI

/// In-memory native ownership and backend stand-in; it never installs a window.
@MainActor
final class VisibleProseTimingFixture {
    private final class Backing: WorkspacePanelVisibilityBacking {
        var showGoal = false
        var consoleVisible = false
        var showTerminal = false

        func activateConsole(_ control: LayoutState.ConsoleActivation) {}
    }

    let panel: WorkspacePanelVisibilityPresentation
    let attachment = UUID()
    var target: PassiveVisibleProseOpeningTiming.BackendTarget?

    init(owner: ChatTurnDisplayPolicy.Owner, root: String, primary: Bool = true) {
        panel = .init(ownerID: owner.windowID, primaryBacking: primary ? Backing() : nil)
        panel.attachWindow(attachment, visible: true)
        target = .init(chatID: owner.chatID, projectRoot: root,
                       visit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1))
    }

    func begin(_ timer: PassiveVisibleProseOpeningTiming, chatID: String, now: ContinuousClock.Instant,
               confirm: Bool = true) -> UUID? {
        let receipt = PassiveVisibleProseOpeningTiming.SceneReceipt(sceneID: panel.ownerID, panel: panel)
        let intent = timer.begin(chatID: chatID, scene: receipt, currentBackend: { [weak self] in self?.target },
                                 now: now)
        if confirm, let intent { timer.confirmSelection(intentID: intent) }
        return intent
    }
}

@MainActor
@Suite("Passive visible native prose opening receipt")
struct PassiveVisibleProseOpeningTimingTests {
    @Test("Default diagnostic off creates no intent, attempt or sample")
    func disabledByDefault() {
        let timing = PassiveVisibleProseOpeningTiming()
        let now = ContinuousClock().now
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "chat", displayGeneration: UUID())
        let scene = VisibleProseTimingFixture(owner: owner, root: "/synthetic")
        let request = scene.begin(timing, chatID: "chat", now: now)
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
        let fixture = VisibleProseTimingFixture(owner: owner, root: "/synthetic")
        let firstIntent = fixture.begin(timing, chatID: "chat", now: now)
        let firstBinding = timing.bind(owner: owner, projectRoot: "/synthetic", panel: fixture.panel, now: now)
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
        let secondIntent = fixture.begin(timing, chatID: "chat", now: now)
        let secondBinding = timing.bind(owner: owner, projectRoot: "/synthetic", panel: fixture.panel, now: now)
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

    @Test("Aligned peer cannot claim or sample the initiating scene's reservation before its first binding")
    func peerBeforeClickedScene() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock().now
        let clicked = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "chat", displayGeneration: UUID())
        let peer = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: clicked.chatID, displayGeneration: UUID())
        // The peer displays the same chat, but did not initiate this opening.
        let fixture = VisibleProseTimingFixture(owner: clicked, root: "/synthetic")
        let foreign = VisibleProseTimingFixture(owner: peer, root: "/synthetic", primary: false)
        let intent = try #require(fixture.begin(timing, chatID: clicked.chatID, now: now))
        let peerBinding = timing.bind(owner: peer, projectRoot: "/synthetic", panel: foreign.panel, now: now)
        #expect(peerBinding == nil)
        if let peerBinding {
            let peerRow = PassiveVisibleProseOpeningTiming.RowTicket(opening: peerBinding, display: peer,
                displayProjectRoot: "/synthetic", messageID: "saved row")
            let peerSample = timing.recordVisibleProse(peerRow, now: now.advanced(by: .milliseconds(2)))
            #expect(!peerSample)
        }
        #expect(timing.hasPendingIntent && timing.snapshot(now: now).samples == 0)
        let clickedBinding = timing.bind(owner: clicked, projectRoot: "/synthetic", panel: fixture.panel, now: now)
        #expect(clickedBinding?.intentID == intent)
        if let clickedBinding {
            let row = PassiveVisibleProseOpeningTiming.RowTicket(opening: clickedBinding, display: clicked,
                displayProjectRoot: "/synthetic", messageID: "saved row")
            let sampled = timing.recordVisibleProse(row, now: now.advanced(by: .milliseconds(7)))
            #expect(sampled)
        }
        let result = timing.snapshot(now: now.advanced(by: .milliseconds(7)))
        #expect(result.attempts == 1 && result.samples == 1 && result.status == .recorded)
        #expect(result.lastSuccessfulElapsed == .milliseconds(7))
    }

    @Test("Foreign scene cannot cancel an existing binding; a remount of its own scene still invalidates it")
    func peerAfterClickedScene() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock().now
        let clicked = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "chat", displayGeneration: UUID())
        let peer = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: clicked.chatID, displayGeneration: UUID())
        let fixture = VisibleProseTimingFixture(owner: clicked, root: "/synthetic")
        let foreign = VisibleProseTimingFixture(owner: peer, root: "/synthetic", primary: false)
        let collision = VisibleProseTimingFixture(owner: clicked, root: "/synthetic")
        _ = fixture.begin(timing, chatID: clicked.chatID, now: now)
        let opening = try #require(timing.bind(owner: clicked, projectRoot: "/synthetic", panel: fixture.panel, now: now))
        let peerBinding = timing.bind(owner: peer, projectRoot: "/synthetic", panel: foreign.panel,
                                      now: now.advanced(by: .seconds(31)))
        #expect(peerBinding == nil)
        #expect(timing.bind(owner: clicked, projectRoot: "/synthetic", panel: collision.panel, now: now) == nil)
        let priorTarget = fixture.target
        fixture.target = nil
        timing.cancelIfSelectionChanged(sceneID: peer.windowID, panel: foreign.panel)
        timing.cancelIfSelectionChanged(sceneID: clicked.windowID, panel: collision.panel)
        #expect(timing.hasPendingIntent && timing.snapshot(now: now).status == .awaitingProse)
        fixture.target = priorTarget
        #expect(timing.bind(owner: clicked, projectRoot: "/synthetic", panel: fixture.panel, now: now) == opening)

        let remount = ChatTurnDisplayPolicy.Owner(windowID: clicked.windowID, chatID: clicked.chatID,
                                                  displayGeneration: UUID())
        #expect(timing.bind(owner: remount, projectRoot: "/synthetic", panel: fixture.panel, now: now) == nil)
        #expect(!timing.hasPendingIntent && timing.snapshot(now: now).status == .cancelled)
        let old = PassiveVisibleProseOpeningTiming.RowTicket(opening: opening, display: clicked,
            displayProjectRoot: "/synthetic", messageID: "saved row")
        #expect(!timing.recordVisibleProse(old, now: now))
        #expect(timing.snapshot(now: now).samples == 0)
    }

    @Test("Unowned initial draw cannot be counted later; independent real display must remain exact")
    func actualDisplayFence() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock().now
        let scene = UUID()
        let openingOwner = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "chat", displayGeneration: UUID())
        let actual = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "chat", displayGeneration: UUID())
        let fixture = VisibleProseTimingFixture(owner: openingOwner, root: "/A")
        _ = fixture.begin(timing, chatID: "chat", now: now)
        let firstBinding = timing.bind(owner: openingOwner, projectRoot: "/A", panel: fixture.panel, now: now)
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
        _ = fixture.begin(timing, chatID: "chat", now: now)
        let nextBinding = timing.bind(owner: openingOwner, projectRoot: "/A", panel: fixture.panel, now: now)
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
        let fixture = VisibleProseTimingFixture(owner: owner, root: "/A")
        let target = fixture.target
        _ = fixture.begin(timing, chatID: "chat", now: now)
        let initial = timing.bind(owner: owner, projectRoot: "/A", panel: fixture.panel, now: now)
        let first = try #require(initial)
        fixture.target = nil
        timing.cancelIfSelectionChanged(sceneID: owner.windowID, panel: fixture.panel)
        fixture.target = target
        timing.cancelIfSelectionChanged(sceneID: owner.windowID, panel: fixture.panel)
        let row = PassiveVisibleProseOpeningTiming.RowTicket(opening: first, display: owner, displayProjectRoot: "/A", messageID: "row")
        #expect(!timing.accepts(row, now: now))
        #expect(timing.snapshot(now: now).status == .cancelled)
        _ = fixture.begin(timing, chatID: "chat", now: now)
        _ = timing.bind(owner: owner, projectRoot: "/A", panel: fixture.panel, now: now)
        let rebind = timing.bind(owner: owner, projectRoot: "/B", panel: fixture.panel, now: now)
        #expect(rebind == nil)
        #expect(timing.snapshot(now: now).status == .cancelled)
        _ = fixture.begin(timing, chatID: "chat", now: now)
        let bound = timing.bind(owner: owner, projectRoot: "/A", panel: fixture.panel, now: now)
        let third = try #require(bound)
        let current = PassiveVisibleProseOpeningTiming.RowTicket(opening: third, display: owner, displayProjectRoot: "/A", messageID: "row")
        #expect(timing.accepts(current, now: now.advanced(by: .seconds(29))))
        #expect(!timing.accepts(current, now: now.advanced(by: .seconds(30))))
        let result = timing.snapshot(now: now.advanced(by: .seconds(30)))
        #expect(result.status == .timedOut && result.samples == 0 && result.attempts == 3)
        #expect(result.lastSuccessfulElapsed == nil)
    }

    @Test("No reservation from an unowned, secondary or obsolete sidebar button")
    func rejectsUnownedAndOldButton() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock.now
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "target", displayGeneration: UUID())
        let secondary = VisibleProseTimingFixture(owner: owner, root: "/A", primary: false)
        #expect(secondary.begin(timing, chatID: owner.chatID, now: now) == nil)
        #expect(timing.begin(chatID: owner.chatID, scene: nil, currentBackend: { nil }, now: now) == nil)
        let fixture = VisibleProseTimingFixture(owner: owner, root: "/A")
        let captured = try #require(PassiveVisibleProseOpeningTiming.SceneReceipt(sceneID: owner.windowID,
                                                                                    panel: fixture.panel))
        fixture.panel.setWindowVisible(false, attachmentID: fixture.attachment)
        fixture.panel.setWindowVisible(true, attachmentID: fixture.attachment)
        #expect(timing.begin(chatID: owner.chatID, scene: captured, currentBackend: { fixture.target }, now: now) == nil)
        #expect(timing.snapshot(now: now).attempts == 0)
    }

    @Test("Only the sealed post-selection backend visit binds; ABA at draw is rejected")
    func backendVisitMustBeSealedAndStayLive() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock.now
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "target", displayGeneration: UUID())
        let fixture = VisibleProseTimingFixture(owner: owner, root: "/A")
        let project = UUID()
        fixture.target = .init(chatID: "old", projectRoot: "/A",
                               visit: .init(projectOwnershipEpoch: project, chatOwnershipEpoch: 1))
        let intent = try #require(fixture.begin(timing, chatID: owner.chatID, now: now, confirm: false))
        fixture.target = .init(chatID: owner.chatID, projectRoot: "/A",
                               visit: .init(projectOwnershipEpoch: project, chatOwnershipEpoch: 2))
        #expect(timing.bind(owner: owner, projectRoot: "/A", panel: fixture.panel, now: now) == nil)
        timing.cancelIfSelectionChanged(sceneID: owner.windowID, panel: fixture.panel)
        #expect(timing.hasPendingIntent)
        timing.confirmSelection(intentID: intent)
        timing.cancelUnconfirmed(intentID: intent)
        #expect(timing.bind(owner: owner, projectRoot: "/arbitrary", panel: fixture.panel, now: now) == nil)
        let opening = try #require(timing.bind(owner: owner, projectRoot: "/A", panel: fixture.panel, now: now))
        let row = PassiveVisibleProseOpeningTiming.RowTicket(opening: opening, display: owner,
            displayProjectRoot: "/A", messageID: "saved row")
        #expect(timing.accepts(row, now: now))
        fixture.target = .init(chatID: "old", projectRoot: "/A",
                               visit: .init(projectOwnershipEpoch: project, chatOwnershipEpoch: 3))
        fixture.target = .init(chatID: owner.chatID, projectRoot: "/A",
                               visit: .init(projectOwnershipEpoch: project, chatOwnershipEpoch: 4))
        #expect(!timing.recordVisibleProse(row, now: now))
        let result = timing.snapshot(now: now)
        #expect(result.status == .cancelled && result.samples == 0)
    }

    @Test("A native hide/reopen invalidates both pre-bind and already-bound reservations")
    func remountedNativeVisitCannotReuseIntent() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock.now
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "target", displayGeneration: UUID())
        let fixture = VisibleProseTimingFixture(owner: owner, root: "/A")
        for alreadyBound in [false, true] {
            _ = try #require(fixture.begin(timing, chatID: owner.chatID, now: now))
            let opening = alreadyBound ? timing.bind(owner: owner, projectRoot: "/A", panel: fixture.panel, now: now) : nil
            fixture.panel.setWindowVisible(false, attachmentID: fixture.attachment)
            fixture.panel.setWindowVisible(true, attachmentID: fixture.attachment)
            if alreadyBound {
                let ticket = try #require(opening)
                let row = PassiveVisibleProseOpeningTiming.RowTicket(opening: ticket, display: owner,
                    displayProjectRoot: "/A", messageID: "saved row")
                #expect(!timing.recordVisibleProse(row, now: now))
            } else {
                #expect(timing.bind(owner: owner, projectRoot: "/A", panel: fixture.panel, now: now) == nil)
            }
            #expect(timing.snapshot(now: now).status == .cancelled)
        }
        #expect(timing.snapshot(now: now).samples == 0)
    }

    @Test("Pending diagnostic does not retain the native panel")
    func pendingDoesNotRetainNativeOwner() throws {
        let timing = PassiveVisibleProseOpeningTiming(enabled: true)
        let now = ContinuousClock.now
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "target", displayGeneration: UUID())
        var fixture: VisibleProseTimingFixture? = .init(owner: owner, root: "/A")
        weak var panel = fixture?.panel
        _ = try #require(fixture?.begin(timing, chatID: owner.chatID, now: now))
        let opening = try #require(timing.bind(owner: owner, projectRoot: "/A", panel: panel, now: now))
        let row = PassiveVisibleProseOpeningTiming.RowTicket(opening: opening, display: owner,
            displayProjectRoot: "/A", messageID: "saved row")
        fixture = nil
        #expect(panel == nil)
        #expect(!timing.recordVisibleProse(row, now: now))
        #expect(timing.snapshot(now: now).status == .cancelled)
        panel = nil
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
        let fixture = VisibleProseTimingFixture(owner: owner, root: "/synthetic")
        _ = fixture.begin(timing, chatID: "synthetic", now: now)
        let bound = timing.bind(owner: owner, projectRoot: "/synthetic", panel: fixture.panel, now: now)
        let ticket = try #require(bound)
        view.proseTiming = timing
        view.proseTimingTicket = .init(opening: ticket, display: owner, displayProjectRoot: "/synthetic", messageID: "row")
        view.clearProseTiming()
        #expect(view.proseTiming == nil && view.proseTimingTicket == nil)
        #expect(timing.snapshot(now: now).samples == 0)
    }
}
