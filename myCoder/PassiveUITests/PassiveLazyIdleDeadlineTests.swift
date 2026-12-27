import AppKit
import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Deterministic clock and row intersections over a real read-only tail.
@MainActor
@Suite("Lazy idle encounters and one-shot scene handoff")
struct PassiveLazyIdleDeadlineTests {
    @MainActor
    private struct Fixture {
        let bridge: DatabaseBridge
        let source: PassiveVisualHistorySource
        let scope: PassiveVisualHistoryScope
        let publication: PassiveLazyPrependRuntime.Publication
        let database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority
        let canonical: ChatFeedSnapshot
        let baseline: PassiveChatPresentationWindow
        let revealed: PassiveChatPresentationWindow
        let lease: PassiveChatRemountLedger.Lease
        let mapping: ChatScrollPrependMapping
        let scroll: NSScrollView
        let tracker = PassiveLazyIdleEncounterTracker()
        let state = PassiveLazyIdleDeadlineState()

        init(revealCount: Int = 2) throws {
            let root = URL(fileURLWithPath: "/synthetic-lazy-deadline")
            let chat = "lazy-idle"
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory)
            try db.insertProject(id: "project", name: "Fixture", path: root.path)
            try db.insertSession(id: chat, projectId: "project", title: "Fixture", directory: root.path)
            // The bounded reader requires a real predecessor outside the raw sixty.
            try db.insertMessage(id: "old-u", sessionId: chat, role: "user", content: "Earlier question")
            try db.insertMessage(id: "old-a", sessionId: chat, role: "assistant", content: "Earlier reply")
            for index in 0..<30 {
                try db.insertMessage(id: "u\(index)", sessionId: chat, role: "user", content: "Question")
                try db.insertMessage(id: "a\(index)", sessionId: chat, role: "assistant", content: "Answer")
            }
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
            let database = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
            let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
            let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root.path, sessionDirectory: root.path,
                                                   hydrationVisitID: UUID(), sourceRevision: UUID())
            let raw = bridge.loadMessageTail(sessionId: chat, take: 60)
            let canonical = ChatFeedRenderLogic.snapshot(from: raw)
            let evidence = try Self.evidence(bridge, canonical, scope, database)
            let baseline = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
            try #require(baseline.hiddenPrefixCount == 40)
            var revealed = baseline
            let plan = try #require(revealed.planOlderTurns(owner: owner, revision: revealed.revision,
                                                            preserving: "u20", count: revealCount))
            let accepted = revealed.commit(plan)
            try #require(accepted)
            let stamp = PassiveLazyPrependStamp(owner: owner, projectRoot: root.path,
                hydrationVisitID: scope.hydrationVisitID, sourceRevision: scope.sourceRevision, revision: UUID())
            self.publication = .init(scope: .init(owner: owner, projectRoot: root.path, hydrationVisitID: scope.hydrationVisitID),
                stamp: stamp, rawIDs: raw.map(\.id), displayedIDs: revealed.presentedIDs, structuralRevision: revealed.revision)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 1200))
            self.mapping = try #require(ChatScrollPrependMapping(scrollView: scroll))
            self.scroll = scroll
            self.lease = .init(scope: .init(sceneID: owner.windowID, chatID: chat, projectRoot: root.path),
                               displayGeneration: UUID())
            self.bridge = bridge
            self.database = database
            self.scope = scope
            self.source = PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge)
            self.canonical = canonical
            self.baseline = baseline
            self.revealed = revealed
        }

        static func evidence(_ bridge: DatabaseBridge, _ canonical: ChatFeedSnapshot, _ scope: PassiveVisualHistoryScope,
                             _ database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority) throws
            -> PassiveChatPresentationWindow.Evidence {
            let raw = bridge.loadMessageTail(sessionId: scope.owner.chatID, take: 60)
            let capture = try #require(PassiveStructuralSpanReceipt.capture(raw: raw, displayed: canonical,
                owner: scope.owner, projectRoot: scope.projectRoot, revision: scope.sourceRevision, protectedIDs: []))
            let span = try #require(try bridge.db.readBoundedLocalDisplayTail(sessionID: scope.owner.chatID,
                                                                             expectedGeneration: database.generation))
            let receipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
                span: span, requested: capture, current: capture))
            return try #require(PassiveChatPresentationWindow.Evidence.validated(receipt: receipt,
                canonical: canonical, owner: scope.owner, projectRoot: scope.projectRoot, sourceRevision: scope.sourceRevision,
                protectedDisplayIDs: [], confirmedBottom: true, searchingOrSeeking: false))
        }

        func record(_ visible: String, at now: ContinuousClock.Instant, bottom: Bool = false,
                    remount: Bool = false) {
            let currentLease = remount ? PassiveChatRemountLedger.Lease(scope: lease.scope, displayGeneration: UUID()) : lease
            let viewport = PassiveLazyViewportReceipt(stamp: publication.stamp, lease: currentLease, mapping: mapping,
                viewportEpoch: bottom ? 2 : 1, observedVisibleIDs: [Data(visible.utf8)],
                isAtPhysicalBottom: bottom, isScrollable: true)
            tracker.record(window: revealed, baseline: baseline, publication: publication, viewport: viewport,
                           database: database, now: now)
        }

        func arm(at now: ContinuousClock.Instant) throws -> PassiveLazyIdleDeadlineState.Ticket {
            let bottom = try #require(tracker.current)
            let request = try #require(state.prepare(observation: bottom, source: source, scope: scope))
            let opening = try #require(try source.open(scope: scope))
            return try #require(state.arm(request, opening: opening, current: bottom, now: now))
        }
    }

    @Test("Only a positive row intersection renews its own group and a new native lease starts empty")
    func tracksGroupsIndividually() throws {
        let f = try Fixture()
        let now = ContinuousClock.now
        f.record("a18", at: now)
        f.record("u19", at: now + .seconds(1))
        f.tracker.noteInput()
        f.record("u18", at: now + .seconds(10))
        f.record("a29", at: now + .seconds(50), bottom: true)
        let bottom = try #require(f.tracker.current)
        #expect(bottom.lastViewedAt == ["u18": now + .seconds(10), "u19": now + .seconds(1)])
        #expect(bottom.idleGroups(at: now + .seconds(300)).isEmpty)
        #expect(bottom.idleGroups(at: now + .seconds(301)) == ["u19"])
        #expect(bottom.idleGroups(at: now + .seconds(310)) == ["u18", "u19"])
        f.record("a29", at: now + .seconds(311), bottom: true, remount: true)
        #expect(f.tracker.current?.mayCheckDeadline == false)
        #expect(f.tracker.current?.lastViewedAt.isEmpty == true)
        f.record("unknown", at: now + .seconds(320))
        #expect(f.tracker.current == nil)
    }

    @Test("A verified claim only hides the contiguous witnessed prefix and cannot be replayed")
    func revalidatesWholeGroups() throws {
        let f = try Fixture()
        let now = ContinuousClock.now
        f.record("a18", at: now)
        f.record("a29", at: now + .seconds(5), bottom: true)
        let bottom = try #require(f.tracker.current)
        let ticket = try f.arm(at: now + .seconds(5))
        #expect(ticket.due == now + .seconds(305))
        #expect(f.state.verify(wakeID: ticket.id, current: bottom, source: f.source, scope: f.scope,
                               now: now + .seconds(304)) == nil)
        let claim = try #require(f.state.verify(wakeID: ticket.id, current: bottom, source: f.source,
                                                 scope: f.scope, now: ticket.due))
        #expect(claim.groups == ["u18"])
        let fresh = try Fixture.evidence(f.bridge, f.canonical, f.scope, f.database)
        let target = try #require(PassiveLazyIdleRehideHandoff.candidate(canonical: f.canonical, evidence: fresh,
            previous: f.revealed, baseline: f.baseline, verified: claim, current: bottom))
        #expect(target.presentedIDs == Array(f.revealed.presentedIDs.dropFirst(2)))
        #expect(target.presentedIDs.first == "u19")
        #expect(f.state.verify(wakeID: ticket.id, current: bottom, source: f.source, scope: f.scope,
                               now: ticket.due + .seconds(1)) == nil)
        f.tracker.noteInput()
        f.record("a29", at: ticket.due, bottom: true)
        let after = try #require(f.tracker.current)
        #expect(PassiveLazyIdleRehideHandoff.candidate(canonical: f.canonical, evidence: fresh,
            previous: f.revealed, baseline: f.baseline, verified: claim, current: after) == nil)
        #expect(f.bridge.messageCount(sessionId: f.scope.owner.chatID) == 62)
    }

    @Test("A parked follow latch cannot veto an eligible lazy idle viewport or permit an opening trim")
    func separatesIdleViewportFromFollowLatch() throws {
        let f = try Fixture()
        let now = ContinuousClock.now
        f.record("a18", at: now)
        f.record("a29", at: now + .seconds(1))
        let away = try #require(f.tracker.current)
        let parked = PassiveStructuralReadViewport.initialTrim(isFollowing: false, releasedByLiveOffset: true)
        #expect(!parked.mayRead)
        #expect(!PassiveStructuralReadViewport.initialTrim(isFollowing: true, releasedByLiveOffset: true).mayRead)
        #expect(PassiveStructuralReadViewport.initialTrim(isFollowing: true, releasedByLiveOffset: false).mayRead)
        #expect(!PassiveStructuralReadViewport.idleRehide(away).mayRead)
        f.record("a29", at: now + .seconds(2), bottom: true)
        let bottom = try #require(f.tracker.current)
        #expect(PassiveStructuralReadViewport.idleRehide(bottom).mayRead)
        #expect(!parked.mayRead)
        f.record("a18", at: now + .seconds(3), bottom: true)
        let oldStillVisible = try #require(f.tracker.current)
        #expect(!PassiveStructuralReadViewport.idleRehide(oldStillVisible).mayRead)
    }

    @Test("Full resident reveal retains idle eligibility while an intervening database write revokes the ticket")
    func rejectsChangedEpoch() throws {
        let f = try Fixture(revealCount: 20)
        let runtime = PassiveLazyStructuralPanelRuntime()
        let installed = runtime.installCandidate(window: f.baseline, sourceRevision: f.scope.sourceRevision,
            scope: f.publication.scope, rawIDs: f.publication.rawIDs,
            hiddenRawIDs: Array(f.publication.rawIDs.prefix(40)), bridge: f.bridge, generation: f.database.generation)
        try #require(installed)
        runtime.window = f.revealed
        runtime.acknowledged = f.publication
        try #require(runtime.recordPublication(f.publication))
        #expect(!runtime.hasHiddenRows && runtime.hasRevealedIdleRows)
        let now = ContinuousClock.now
        f.record("u0", at: now)
        f.record("a29", at: now, bottom: true)
        let ticket = try f.arm(at: now)
        try f.bridge.db.insertMessage(id: "a0", sessionId: f.scope.owner.chatID, role: "assistant", content: "Changed")
        #expect(f.state.verify(wakeID: ticket.id, current: f.tracker.current, source: f.source,
                               scope: f.scope, now: ticket.due) == nil)
        #expect(f.state.armed == nil && f.state.verified == nil)
        #expect(runtime.takeAcknowledgedIdleRelease() == nil)
    }
}
