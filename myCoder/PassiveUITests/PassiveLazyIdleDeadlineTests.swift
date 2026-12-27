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
        let backendVisit = WorkspaceSceneBackendVisit(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1)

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

        func identity(directory: String? = nil, visit: WorkspaceSceneBackendVisit? = nil,
                      sourceOverride: PassiveVisualHistorySource? = nil) -> PassiveLazyIdleEncounterTracker.SourceIdentity {
            let directory = directory ?? scope.sessionDirectory
            let route = PassiveVisualHistoryScope(owner: scope.owner, projectRoot: scope.projectRoot,
                sessionDirectory: directory, hydrationVisitID: scope.hydrationVisitID, sourceRevision: scope.sourceRevision)
            return .init(scope: route, backendScope: .init(projectID: "project", projectPath: scope.projectRoot,
                                                          chatID: scope.owner.chatID, chatDirectory: directory),
                         backendVisit: visit ?? backendVisit, sourceObjectID: ObjectIdentifier(sourceOverride ?? source))
        }

        func record(_ visible: String, at now: ContinuousClock.Instant, bottom: Bool = false,
                    remount: Bool = false, into target: PassiveLazyIdleEncounterTracker? = nil,
                    bindSource: Bool = false, sourceIdentity: PassiveLazyIdleEncounterTracker.SourceIdentity? = nil) {
            let currentLease = remount ? PassiveChatRemountLedger.Lease(scope: lease.scope, displayGeneration: UUID()) : lease
            let viewport = PassiveLazyViewportReceipt(stamp: publication.stamp, lease: currentLease, mapping: mapping,
                viewportEpoch: bottom ? 2 : 1, observedVisibleIDs: [Data(visible.utf8)],
                isAtPhysicalBottom: bottom, isScrollable: true)
            (target ?? tracker).record(window: revealed, baseline: baseline, publication: publication, viewport: viewport,
                                       database: database, source: bindSource ? source : nil,
                                       sourceIdentity: bindSource ? (sourceIdentity ?? identity()) : nil, now: now)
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

    @Test("An exact marker gap retains only historical intersections and forces a fresh complete deadline",
          arguments: [false, true])
    func sameAttachmentMarkerGap(inputBeforeGap: Bool) throws {
        let f = try Fixture(), runtime = PassiveLazyStructuralPanelRuntime()
        let tracker = runtime.idleObservation, state = runtime.idleDeadline, now = ContinuousClock.now
        f.record("a18", at: now, into: tracker, bindSource: true)
        f.record("a29", at: now + .seconds(5), bottom: true, into: tracker, bindSource: true)
        let first = try #require(tracker.current)
        let opening = try #require(try f.source.open(scope: f.scope))
        let wrongRoute = state.prepare(observation: first, source: f.source, scope: f.identity(directory: "").scope)
        #expect(wrongRoute == nil)
        let firstRequest = try #require(state.prepare(observation: first, source: f.source, scope: f.scope))
        let old = try #require(state.arm(firstRequest, opening: opening, current: first, now: now + .seconds(5)))
        if inputBeforeGap { runtime.noteIdleInput() }
        let priorInteraction = tracker.interactionID, priorRelease = runtime.idleReleaseInteractionID
        runtime.suspendIdleEncounterForMarkerGap(publication: f.publication, database: f.database,
                                                lease: f.lease, mapping: f.mapping, source: f.source,
                                                sourceIdentity: f.identity())
        #expect(tracker.current == nil && tracker.historicalEncounterCount == 1)
        #expect(tracker.interactionID != priorInteraction && runtime.idleReleaseInteractionID != priorRelease)
        #expect(state.request == nil && state.armed == nil && state.verified == nil)
        #expect(state.verify(wakeID: old.id, current: first, source: f.source, scope: f.scope, now: old.due) == nil)
        f.record("a29", at: now + .seconds(10), bottom: true, into: tracker, bindSource: true)
        let bottom = try #require(tracker.current)
        #expect(bottom.mayCheckDeadline && bottom.lastViewedAt == ["u18": now])
        let newRequest = try #require(state.prepare(observation: bottom, source: f.source, scope: f.scope))
        let freshOpening = try #require(try f.source.open(scope: f.scope))
        let fresh = try #require(state.arm(newRequest, opening: freshOpening, current: bottom, now: now + .seconds(10)))
        #expect(fresh.id != old.id && fresh.due == now + .seconds(310))
        #expect(state.verify(wakeID: fresh.id, current: bottom, source: f.source, scope: f.scope,
                             now: now + .seconds(309)) == nil)
        let verified = try #require(state.verify(wakeID: fresh.id, current: bottom, source: f.source,
                                                 scope: f.scope, now: fresh.due))
        #expect(verified.groups == ["u18"] && f.bridge.messageCount(sessionId: f.scope.owner.chatID) == 62)
    }

    @Test("A marker gap cannot carry an encounter across an unknown or changed source, publication or native mapping",
          arguments: ["source", "missingSource", "missingIdentity", "directory", "backendABA",
                      "lease", "mapping", "publication", "database", "invalid"])
    func rejectsForeignMarkerGap(change: String) throws {
        let f = try Fixture(), runtime = PassiveLazyStructuralPanelRuntime(), now = ContinuousClock.now
        let tracker = runtime.idleObservation
        f.record("a18", at: now, into: tracker, bindSource: true)
        runtime.noteIdleInput()
        let otherDB = try Fixture()
        let otherSource = PassiveVisualHistorySource(sceneID: f.scope.owner.windowID, bridge: f.bridge)
        let otherLease = PassiveChatRemountLedger.Lease(scope: f.lease.scope, displayGeneration: UUID())
        let otherStamp = PassiveLazyPrependStamp(owner: f.publication.stamp.owner,
            projectRoot: f.publication.stamp.projectRoot, hydrationVisitID: f.publication.stamp.hydrationVisitID,
            sourceRevision: f.publication.stamp.sourceRevision, revision: UUID())
        let otherPublication = PassiveLazyPrependRuntime.Publication(scope: f.publication.scope, stamp: otherStamp,
            rawIDs: f.publication.rawIDs, displayedIDs: f.publication.displayedIDs,
            structuralRevision: f.publication.structuralRevision)
        let otherMapping = otherDB.mapping
        let returned = WorkspaceSceneBackendVisit(projectOwnershipEpoch: f.backendVisit.projectOwnershipEpoch,
                                                   chatOwnershipEpoch: f.backendVisit.chatOwnershipEpoch + 2)
        let identity = f.identity(directory: change == "directory" ? "" : nil,
                                  visit: change == "backendABA" ? returned : nil,
                                  sourceOverride: change == "source" ? otherSource : nil)
        if change == "invalid" {
            runtime.invalidateIdleEncounter(reason: "native-invalid")
        } else {
            runtime.suspendIdleEncounterForMarkerGap(publication: change == "publication" ? otherPublication : f.publication,
                database: change == "database" ? otherDB.database : f.database,
                lease: change == "lease" ? otherLease : f.lease, mapping: change == "mapping" ? otherMapping : f.mapping,
                source: change == "missingSource" ? nil : (change == "source" ? otherSource : f.source),
                sourceIdentity: change == "missingIdentity" ? nil : identity)
        }
        #expect(tracker.current == nil && tracker.historicalEncounterCount == 0)
        f.record("a29", at: now + .seconds(1), bottom: true, into: tracker, bindSource: true)
        #expect(tracker.current?.mayCheckDeadline == false && tracker.current?.lastViewedAt.isEmpty == true)
    }

    @Test("A changed saved directory or returned backend visit invalidates even a new positive bottom",
          arguments: ["directory", "backendABA"])
    func rejectsChangedPositiveSource(change: String) throws {
        let f = try Fixture(), runtime = PassiveLazyStructuralPanelRuntime(), now = ContinuousClock.now
        let tracker = runtime.idleObservation, state = runtime.idleDeadline
        f.record("a18", at: now, into: tracker, bindSource: true)
        f.record("a29", at: now + .seconds(1), bottom: true, into: tracker, bindSource: true)
        let old = try #require(tracker.current)
        let opening = try #require(try f.source.open(scope: f.scope))
        let request = try #require(state.prepare(observation: old, source: f.source, scope: f.scope))
        let ticket = try #require(state.arm(request, opening: opening, current: old, now: now + .seconds(1)))
        let sameInteraction = tracker.interactionID, priorRelease = runtime.idleReleaseInteractionID
        f.record("a29", at: now + .milliseconds(1500), bottom: true, into: tracker, bindSource: true)
        runtime.reconcileIdleEncounterRecord(previousInteractionID: sameInteraction)
        #expect(state.armed?.ticket.id == ticket.id && runtime.idleReleaseInteractionID == priorRelease)
        let returned = WorkspaceSceneBackendVisit(projectOwnershipEpoch: f.backendVisit.projectOwnershipEpoch,
                                                   chatOwnershipEpoch: f.backendVisit.chatOwnershipEpoch + 2)
        let changed = f.identity(directory: change == "directory" ? "" : nil,
                                 visit: change == "backendABA" ? returned : nil)
        f.record("a29", at: now + .seconds(2), bottom: true, into: tracker, bindSource: true, sourceIdentity: changed)
        let current = try #require(tracker.current)
        #expect(current.visit.sourceIdentity == changed && current.lastViewedAt.isEmpty && !current.mayCheckDeadline)
        #expect(current.publication.interactionID != old.publication.interactionID)
        runtime.reconcileIdleEncounterRecord(previousInteractionID: sameInteraction)
        #expect(runtime.idleReleaseInteractionID != priorRelease)
        #expect(state.verify(wakeID: ticket.id, current: old, source: f.source, scope: f.scope, now: ticket.due) == nil)
        #expect(state.request == nil && state.armed == nil && state.verified == nil)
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
