import AppKit
import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
@testable import MyCoderUI

/// A mounted, offscreen native component: the coalescer consumes one fixture
/// input version following real clip movement before widening, then a canceled issued reveal keeps
/// its actual wider membership without a second request or corrective scroll.
@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("One older input cannot reveal again after settlement; canceled issued body keeps native offset and IDs")
    func coalescedOlderIntentAndRetainedIssuedReveal() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let chat = "synthetic-coalesced-resident"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("resident-input-" + UUID().uuidString)
        let db = try makeRehideDatabase(chat: chat, root: root.path)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let raw = bridge.loadMessageTail(sessionId: chat, take: ChatWindowLogic.initialTail)
        let fixture = try IdleRehideFixture(raw: raw, chat: chat, projectRoot: root.path)
        let mount = Mount(IdleRehideContent(fixture: fixture))
        let coordinator = PassiveLazyStructuralPanelRuntime()
        ChatScrollBridge.shared.detach()
        defer {
            fixture.runtime.suspend()
            ChatScrollBridge.shared.detach()
            mount.close()
        }
        let initial = try await initialRehideWindow(fixture, db: db, mount: mount)
        try #require(coordinator.installCandidate(window: initial, sourceRevision: fixture.sourceRevision,
            scope: fixture.baseScope, rawIDs: raw.map(\.id),
            hiddenRawIDs: Array(initial.canonicalIDs.prefix(initial.hiddenPrefixCount)),
            bridge: bridge, generation: generation))
        coordinator.window = initial
        coordinator.desired = fixture.publication
        coordinator.acknowledged = fixture.publication
        let bottom = try await rehideBottom(fixture, mount: mount, phase: "coalesce-start")
        let scroll = try #require(fixture.ledger.currentLazyNativeScroll(lease: bottom.lease))
        let origin = ChatScrollBridge.shared.snapshot(for: scroll)
        let pixel = 1 / bottom.scale
        try move(scroll, from: origin.offsetY, to: min(32, origin.maxOffsetY - 2 * pixel))
        let reading = try await actualAnchor(fixture, mount: mount) { !$0.isAtPhysicalBottom }
        let current = ChatScrollBridge.shared.snapshot(for: scroll)
        try #require(origin.offsetY - current.offsetY >= pixel)
        try #require(current.offsetY < current.viewportHeight * ChatWindowLogic.prefetchScreens)
        let wheel = PassiveResidentOlderIntent.wheelIntent(deltaY: 3)
        #expect(wheel == true)
        let explicitDirection = coordinator.olderIntent.resolveDirection(version: 1, explicit: wheel)
        #expect(explicitDirection == true)
        let zeroPacket = PassiveResidentOlderIntent.wheelIntent(deltaY: 0)
        #expect(zeroPacket == nil)
        let phaseDirection = coordinator.olderIntent.resolveDirection(version: 1, explicit: zeroPacket)
        #expect(phaseDirection == true)
        let settled = coordinator.olderIntent.resolveDirection(version: 1, explicit: nil)
        let older = PassiveResidentOlderIntent.isOlder(explicit: settled, origin: origin, current: current, scale: reading.scale)
        let firstClaim = older && coordinator.olderIntent.claim(version: 1, isOlder: older)
        try #require(firstClaim)

        var correctionCancelled = false
        try #require(coordinator.beginReveal(native: fixture.runtime, onCompletion: { _, accepted in
            correctionCancelled = !accepted
        }))
        try #require(coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger))
        let wider = try #require(coordinator.window)
        try fixture.publish(wider)
        try #require(coordinator.recordPublication(fixture.publication))
        // Cancel exact issued native correction before its deferred proxy;
        // the actual body remains wider and may settle on the reader's position.
        try #require(coordinator.retainIssuedRevealWithoutCorrection(native: fixture.runtime))
        #expect(coordinator.revealCorrectionCancelled && coordinator.isTransitionPending)
        #expect(fixture.publication.displayedIDs == wider.presentedIDs)
        let expanded = try await actualAnchor(fixture, mount: mount) {
            $0.maxOffsetY - reading.maxOffsetY >= pixel
        }
        let expandedSnapshot = ChatScrollBridge.shared.snapshot(for: scroll)
        let movedOffset = expandedSnapshot.offsetY + pixel <= expandedSnapshot.maxOffsetY
            ? expandedSnapshot.offsetY + pixel : expandedSnapshot.offsetY - pixel
        try move(scroll, from: expandedSnapshot.offsetY, to: movedOffset)
        let moved = try await actualAnchor(fixture, mount: mount) {
            abs($0.offsetY - movedOffset) < pixel / 2
        }
        let before = ChatScrollBridge.shared.snapshot(for: scroll)
        try #require(coordinator.acknowledgeRetainedReveal(
            publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger))
        let after = ChatScrollBridge.shared.snapshot(for: scroll)
        #expect(after.offsetY == before.offsetY && abs(after.offsetY - moved.offsetY) < pixel / 2)
        #expect(after.maxOffsetY == before.maxOffsetY && fixture.correctionProxyCount == 0)
        #expect(coordinator.acknowledged == fixture.publication && !coordinator.isTransitionPending)
        #expect(coordinator.window?.presentedIDs == wider.presentedIDs && wider.presentedIDs.count == 22)
        // A duplicate settled callback sees a genuine near-top native body,
        // but must not consume that same original older input again.
        let duplicateClaim = coordinator.olderIntent.claim(version: 1, isOlder: true)
        #expect(!duplicateClaim)
        let downwardClaim = coordinator.olderIntent.claim(version: 2, isOlder: false)
        #expect(!downwardClaim)
        let nextClaim = coordinator.olderIntent.claim(version: 3, isOlder: true)
        #expect(nextClaim)
        let cancellationDeadline = ContinuousClock.now + .milliseconds(250)
        while !correctionCancelled && ContinuousClock.now < cancellationDeadline {
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(correctionCancelled && expanded.lease == moved.lease)
        #expect(fixture.publication.rawIDs == raw.map(\.id) && bridge.messageCount(sessionId: chat) == 300)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("A resized or remounted retained reveal needs its new row and retires old encounters without correction",
          arguments: [false, true])
    func retainedRevealFreshAttachment(remount: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let chat = "synthetic-resident-fresh-attachment"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("resident-attachment-" + UUID().uuidString)
        let db = try makeRehideDatabase(chat: chat, root: root.path)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let generation = try #require(db.startupReadReceipt)
        let raw = bridge.loadMessageTail(sessionId: chat, take: ChatWindowLogic.initialTail)
        let fixture = try IdleRehideFixture(raw: raw, chat: chat, projectRoot: root.path)
        var mount = Mount(IdleRehideContent(fixture: fixture))
        let coordinator = PassiveLazyStructuralPanelRuntime()
        ChatScrollBridge.shared.detach()
        defer {
            fixture.runtime.suspend()
            ChatScrollBridge.shared.detach()
            mount.close()
        }
        let baseline = try await initialRehideWindow(fixture, db: db, mount: mount)
        let previous = try await revealRehideWindow(fixture, initial: baseline, mount: mount)
        try #require(coordinator.installCandidate(window: baseline, sourceRevision: fixture.sourceRevision,
            scope: fixture.baseScope, rawIDs: raw.map(\.id),
            hiddenRawIDs: Array(baseline.canonicalIDs.prefix(baseline.hiddenPrefixCount)),
            bridge: bridge, generation: generation))
        coordinator.window = previous
        coordinator.desired = fixture.publication
        coordinator.acknowledged = fixture.publication
        let oldPublication = fixture.publication
        let oldEarlier = try #require(previous.presentedIDs.first)
        let currentBefore = try await actualAnchor(fixture, mount: mount) { _ in true }
        let scroll = try #require(fixture.ledger.currentLazyNativeScroll(lease: currentBefore.lease))
        try move(scroll, from: currentBefore.offsetY, to: 0)
        let oldEncounter = try await actualAnchor(fixture, mount: mount) {
            $0.rowID == oldEarlier && !$0.isAtPhysicalBottom
        }
        let database = try #require(PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge))
        // Native markers remain real but the offscreen fixture supplies the
        // tracker-input receipt explicitly. This is a state reset test, not
        // an onscreen visibility proof or an elapsed idle release.
        try recordFixtureIdle(coordinator, fixture: fixture, baseline: baseline, window: previous,
                              database: database, anchor: oldEncounter)
        let oldGroups = try #require(coordinator.idleObservation.current?.encounteredGroups)
        try #require(oldGroups == [oldEarlier])
        let oldBottom = try await rehideBottom(fixture, mount: mount, phase: "fresh-old-bottom")
        try recordFixtureIdle(coordinator, fixture: fixture, baseline: baseline, window: previous,
                              database: database, anchor: oldBottom)
        let oldObservation = try #require(coordinator.idleObservation.current)
        let source = PassiveVisualHistorySource(sceneID: fixture.baseScope.owner.windowID, bridge: bridge)
        let scope = PassiveVisualHistoryScope(owner: fixture.baseScope.owner, projectRoot: root.path,
            sessionDirectory: root.path, hydrationVisitID: fixture.baseScope.hydrationVisitID,
            sourceRevision: fixture.sourceRevision)
        let request = try #require(coordinator.idleDeadline.prepare(observation: oldObservation, source: source, scope: scope))
        let opening = try #require(try source.open(scope: scope))
        let oldTicket = try #require(coordinator.idleDeadline.arm(request, opening: opening, current: oldObservation, now: .now))
        try move(scroll, from: oldBottom.offsetY, to: 0)
        let reading = try await actualAnchor(fixture, mount: mount) { !$0.isAtPhysicalBottom && $0.rowID == oldEarlier }
        try #require(coordinator.beginReveal(native: fixture.runtime, onCompletion: { _, _ in }))
        try #require(coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger))
        let wider = try #require(coordinator.window)
        try fixture.publish(wider)
        try #require(coordinator.recordPublication(fixture.publication))
        try #require(coordinator.retainIssuedRevealWithoutCorrection(native: fixture.runtime))
        let oldInteraction = coordinator.idleObservation.interactionID
        let added = Array(wider.presentedIDs.prefix(wider.presentedIDs.count - previous.presentedIDs.count))
        try #require(added.count == 2 && wider.presentedIDs.count == 24)
        let proxyCount = fixture.correctionProxyCount

        if remount {
            mount.close()
            mount = Mount(IdleRehideContent(fixture: fixture))
        } else {
            mount.window.setContentSize(NSSize(width: mount.host.frame.width, height: mount.host.frame.height + 240))
        }
        let fresh = try await actualAnchor(fixture, mount: mount) { !$0.hasSameAttachment(as: reading) }
        if remount { #expect(fresh.lease != reading.lease) }
        else {
            #expect(fresh.lease == reading.lease && fresh.viewportHeight != reading.viewportHeight)
        }
        let freshScroll = try #require(fixture.ledger.currentLazyNativeScroll(lease: fresh.lease))
        let freshBottom = try await rehideBottom(fixture, mount: mount, phase: "fresh-new-bottom")
        try #require(!freshBottom.hasSameAttachment(as: reading))
        // A retained suffix marker alone cannot acknowledge a new attachment.
        #expect(!coordinator.acknowledgeRetainedReveal(publication: fixture.publication,
            native: fixture.runtime, ledger: fixture.ledger))
        #expect(!coordinator.acknowledgeRetainedReveal(publication: oldPublication,
            native: fixture.runtime, ledger: fixture.ledger))
        #expect(coordinator.revealCorrectionCancelled && coordinator.isTransitionPending)
        try move(freshScroll, from: freshBottom.offsetY, to: 0)
        let positive = try await actualAnchor(fixture, mount: mount) {
            added.contains($0.rowID) && !$0.hasSameAttachment(as: reading)
        }
        let before = ChatScrollBridge.shared.snapshot(for: freshScroll)
        try #require(coordinator.acknowledgeRetainedReveal(publication: fixture.publication,
            native: fixture.runtime, ledger: fixture.ledger))
        let after = ChatScrollBridge.shared.snapshot(for: freshScroll)
        #expect(after.offsetY == before.offsetY && abs(after.offsetY - positive.offsetY) < 1 / positive.scale)
        #expect(after.maxOffsetY == before.maxOffsetY && fixture.correctionProxyCount == proxyCount)
        #expect(coordinator.acknowledged == fixture.publication && !coordinator.isTransitionPending)
        #expect(coordinator.window?.presentedIDs == wider.presentedIDs && coordinator.idleObservation.current == nil)
        #expect(coordinator.idleObservation.interactionID != oldInteraction)
        #expect(coordinator.idleDeadline.request == nil && coordinator.idleDeadline.armed == nil)
        #expect(coordinator.idleDeadline.verify(wakeID: oldTicket.id, current: oldObservation,
            source: source, scope: scope, now: oldTicket.due) == nil)
        let returned = try await rehideBottom(fixture, mount: mount, phase: "fresh-return")
        try recordFixtureIdle(coordinator, fixture: fixture, baseline: baseline, window: wider,
                              database: database, anchor: returned)
        #expect(coordinator.idleObservation.current?.encounteredGroups.isEmpty == true)
        #expect(coordinator.idleObservation.current?.mayCheckDeadline == false)
        #expect(fixture.publication.rawIDs == raw.map(\.id) && bridge.messageCount(sessionId: chat) == 300)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    /// Real local intersecting marker, deliberately injected into the pure
    /// encounter tracker because this component window stays offscreen.
    private func recordFixtureIdle(_ coordinator: PassiveLazyStructuralPanelRuntime, fixture: IdleRehideFixture,
                                   baseline: PassiveChatPresentationWindow, window: PassiveChatPresentationWindow,
                                   database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority,
                                   anchor: PassiveLazyNativeRowSample) throws {
        let native = try #require(fixture.ledger.currentLazyViewport(lease: anchor.lease))
        let viewport = PassiveLazyViewportReceipt(stamp: fixture.publication.stamp, lease: anchor.lease,
            mapping: anchor.mapping, viewportEpoch: native.epoch, observedVisibleIDs: [Data(anchor.rowID.utf8)],
            isAtPhysicalBottom: anchor.isAtPhysicalBottom, isScrollable: anchor.maxOffsetY >= 1 / anchor.scale)
        coordinator.idleObservation.record(window: window, baseline: baseline, publication: fixture.publication,
                                           viewport: viewport, database: database)
    }

    @Test("A phase-only resident packet preserves only its same-version explicit older or down direction")
    func residentWheelPhaseDirection() {
        var intent = PassiveResidentOlderIntent()
        #expect(PassiveResidentOlderIntent.wheelIntent(deltaY: 0) == nil)
        #expect(PassiveResidentOlderIntent.wheelIntent(deltaY: 0.0001) == nil)
        #expect(PassiveResidentOlderIntent.wheelIntent(deltaY: .infinity) == nil)
        let older = intent.resolveDirection(version: 1, explicit: PassiveResidentOlderIntent.wheelIntent(deltaY: 3))
        #expect(older == true)
        let retainedOlder = intent.resolveDirection(version: 1, explicit: nil)
        #expect(retainedOlder == true)
        let firstClaim = intent.claim(version: 1, isOlder: true)
        #expect(firstClaim)
        let duplicateClaim = intent.claim(version: 1, isOlder: true)
        #expect(!duplicateClaim)
        let down = intent.resolveDirection(version: 2, explicit: PassiveResidentOlderIntent.wheelIntent(deltaY: -3))
        #expect(down == false)
        let retainedDown = intent.resolveDirection(version: 2, explicit: nil)
        #expect(retainedDown == false)
        let unknown = intent.resolveDirection(version: 3, explicit: nil)
        #expect(unknown == nil)
        let noVersion = intent.resolveDirection(version: 0, explicit: nil)
        #expect(noVersion == nil)
        var replacement = PassiveResidentOlderIntent()
        let fresh = replacement.resolveDirection(version: 1, explicit: nil)
        #expect(fresh == nil)
    }

    @Test("A settled unknown direction needs a genuine physical upward delta in the same native extent")
    func unknownResidentDirection() {
        var origin = ChatScrollBridge.Snapshot.empty
        origin.offsetY = 100
        origin.maxOffsetY = 500
        origin.viewportHeight = 200
        var current = origin
        current.offsetY = 99.5
        #expect(PassiveResidentOlderIntent.isOlder(explicit: nil, origin: origin, current: current, scale: 2))
        #expect(!PassiveResidentOlderIntent.isOlder(explicit: nil, origin: origin, current: current, scale: 1))
        current.maxOffsetY -= 10
        #expect(!PassiveResidentOlderIntent.isOlder(explicit: nil, origin: origin, current: current, scale: 2))
        #expect(!PassiveResidentOlderIntent.isOlder(explicit: false, origin: origin, current: current, scale: 2))
        #expect(PassiveResidentOlderIntent.isOlder(explicit: true, origin: nil, current: current, scale: 2))
    }

    /// Positive actual current stamped marker, no focus or injected geometry.
    private func actualAnchor(_ fixture: IdleRehideFixture, mount: Mount,
                              matches: (PassiveLazyNativeRowSample) -> Bool) async throws -> PassiveLazyNativeRowSample {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: PassiveLazyNativeRowSample?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let now = fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger),
               matches(now), fixture.ledger.currentLazyNativeScroll(lease: now.lease)?.window === mount.window {
                if previous == now { return now }
                previous = now
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw NativeResidentOlderReadError.missingMarker
    }

    private enum NativeResidentOlderReadError: Error { case missingMarker }
}
