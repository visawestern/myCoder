import AppKit
import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

extension NativePassiveEagerRevealControllerTests {
    /// Real native publications and viewport intersections. Only the deadline clock
    /// and the call representing reader input are injected at the panel runtime.
    @Test("Reader input cancels an unissued idle rehide and revokes an already published one",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_POSITIVE_LAZY_IDLE_WINDOW"] == "1"),
          arguments: [false, true])
    func lazyIdleRehideInteractionVeto(inputAfterPublication: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = URL(fileURLWithPath: "/synthetic/idle-interaction"), chat = "idle-interaction"
        let db = try makeRehideDatabase(chat: chat, root: root.path)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let raw = bridge.loadMessageTail(sessionId: chat, take: ChatWindowLogic.initialTail)
        let fixture = try IdleRehideFixture(raw: raw, chat: chat, projectRoot: root.path)
        let mount = Mount(IdleRehideContent(fixture: fixture), visibleOnScreen: true)

        let panel = PassiveLazyStructuralPanelRuntime(), native = fixture.runtime, ledger = fixture.ledger
        defer {
            panel.discard(native: native)
            native.suspend()
            mount.close()
        }
        let initial = try await initialRehideWindow(fixture, db: db, mount: mount)
        let revealed = try await revealRehideWindow(fixture, initial: initial, mount: mount)
        let old = fixture.publication, owner = old.scope.owner
        try #require(panel.installCandidate(window: initial, sourceRevision: fixture.sourceRevision,
            scope: fixture.baseScope, rawIDs: old.rawIDs,
            hiddenRawIDs: Array(initial.canonicalIDs.prefix(initial.hiddenPrefixCount)),
            bridge: bridge, generation: generation))
        panel.window = revealed
        try #require(panel.recordPublication(old))
        panel.acknowledged = old
        let source = PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge)
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: root.path, sessionDirectory: root.path,
            hydrationVisitID: old.scope.hydrationVisitID, sourceRevision: fixture.sourceRevision)
        let identity = PassiveLazyIdleEncounterTracker.SourceIdentity(scope: scope,
            backendScope: .init(projectID: "fixture", projectPath: root.path, chatID: chat, chatDirectory: root.path),
            backendVisit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1),
            sourceObjectID: ObjectIdentifier(source))
        let seen = try await encounterEarlierRehideGroup(fixture, initial: initial, revealed: revealed, mount: mount)
        panel.observeIdleViewport(native: native, ledger: ledger, source: source, sourceIdentity: identity)
        try #require(panel.idleObservation.current?.observedGroups == seen)
        panel.noteIdleInput()
        let bottom = try await rehideBottom(fixture, mount: mount, phase: "idle-interaction")
        let proxyCount = fixture.correctionProxyCount

        // The second attempt needs fresh native, storage and deadline authority
        // even though cancelling the first did not change the displayed IDs.
        for attempt in 0...1 {
            panel.observeIdleViewport(native: native, ledger: ledger, source: source, sourceIdentity: identity)
            let observed = try #require(panel.idleObservation.current)
            let state = panel.idleDeadline
            let request = try #require(state.prepare(observation: observed, source: source, scope: scope))
            let opening = try #require(try source.open(scope: scope))
            let start = ContinuousClock.now + .seconds(300 * attempt)
            let ticket = try #require(state.arm(request, opening: opening, current: observed, now: start))
            let verified = try #require(state.verify(wakeID: ticket.id, current: observed, source: source,
                                                    scope: scope, now: ticket.due))
            try #require(verified.groups == seen)
            let evidence = try rehideEvidence(fixture, db: db, confirmedBottom: bottom.isAtPhysicalBottom)
            let target = try #require(PassiveLazyIdleRehideHandoff.candidate(canonical: fixture.canonical,
                evidence: evidence, previous: revealed, baseline: initial, verified: verified, current: observed))
            let id = try #require(panel.beginIdleRehide(target: target, verified: verified, native: native, ledger: ledger))
            try #require(panel.trimID == id && !panel.trimIssued)
            if attempt == 0 {
                panel.noteIdleInput()
                #expect(!panel.prepareBody(native: native, ledger: ledger))
                try #require(panel.cancelUnissuedIdleRehide(native: native))
                #expect(panel.window?.revision == revealed.revision && panel.acknowledged == old && panel.desired == old)
                #expect(panel.takeAcknowledgedIdleRelease() == nil && fixture.publication == old)
                #expect(panel.beginIdleRehide(target: target, verified: verified, native: native, ledger: ledger) == nil)
                continue
            }
            try #require(panel.prepareBody(native: native, ledger: ledger))
            try fixture.publish(target)
            try #require(panel.recordPublication(fixture.publication))
            let last = try #require(fixture.publication.displayedIDs.last)
            _ = try await rehideSettled(fixture, mount: mount, rowID: last, phase: "idle-issued") { $0.rowVisible }
            let viewport = try #require(native.registry.observedViewportReceipt(stamp: fixture.publication.stamp,
                presentedIDs: fixture.publication.displayedIDs, ledger: ledger))
            try #require(viewport.isAtPhysicalBottom && viewport.observedVisibleIDs == observed.viewport.observedVisibleIDs)
            if inputAfterPublication { panel.noteIdleInput() }
            #expect(!panel.cancelUnissuedIdleRehide(native: native))
            let outcome = panel.acknowledgeTrim(publication: fixture.publication, native: native, ledger: ledger)
            if inputAfterPublication {
                #expect(outcome == .rejected && panel.acknowledged == old)
                #expect(panel.takeAcknowledgedIdleRelease() == nil)
            } else {
                try #require(outcome == .confirmed && panel.acknowledged == fixture.publication)
                let release = try #require(panel.takeAcknowledgedIdleRelease())
                #expect(release.removedIDs == Array(old.displayedIDs.prefix(2)))
                #expect(panel.takeAcknowledgedIdleRelease() == nil)
            }
            #expect(fixture.correctionProxyCount == proxyCount)
            #expect(db.startupReadReceipt == generation && bridge.messageCount(sessionId: chat) == 300)
        }
    }
}
