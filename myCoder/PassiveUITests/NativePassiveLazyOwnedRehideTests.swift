import AppKit
import Foundation
import SQLite
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
private final class OwnedRehideWitness {
    private(set) weak var question: PathClickTextView?
    private(set) weak var answer: PathClickTextView?
    private(set) weak var retained: PathClickTextView?

    func capture(in view: NSView, pair: [String], tail: String) {
        if let host = view as? PassiveOwnedMarkdownTextHost, let child = host.child {
            guard child.window != nil, let id = child.renderPoolRowReceipt?.messageID, child.string.trimmingCharacters(in: .whitespacesAndNewlines) == id else { return }
            if id == pair.first { question = child }
            if id == pair.last { answer = child }
            if id == tail { retained = child }
            return
        }
        for subview in view.subviews { capture(in: subview, pair: pair, tail: tail) }
    }

    var pairPresent: Bool { question?.window != nil && answer?.window != nil }
    var bothReleased: Bool { question == nil && answer == nil }
}

/// This opt-in positive path requires a visible native window. It checks
/// the renderer under the real lazy row scope and the actual native ack.
/// D3's elapsed-time policy is covered independently.
@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Native owned text detaches after same-window rehide and renders again on reveal",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_INLINE_STATS"] == "1"))
    func lazyOwnedNativeRehideAndReturn() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let services = AppUIServices(), pool = services.textViewPool, lease = pool.createSceneLease()
        let root = URL(fileURLWithPath: "/synthetic/owned-rehide"), chat = "owned-rehide"
        let db = try makeRehideDatabase(chat: chat, root: root.path)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only = ON")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let raw = bridge.loadMessageTail(sessionId: chat, take: ChatWindowLogic.initialTail)
        let fixture = try IdleRehideFixture(raw: raw, chat: chat, projectRoot: root.path, sceneID: lease.ownerID)
        let content = IdleRehideContent(fixture: fixture, renderText: true)
            .environment(services)
            .environment(\.passiveTextPoolReturnAuthorization, lease.returnAuthorization)
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
        let mount = Mount(content, visibleOnScreen: true)
        // A SwiftPM runner does not own the foreground app or its Space.
        // Keep the opt-in, non-key fixture visible without activating it.
        mount.window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        mount.window.level = .floating
        mount.window.orderFrontRegardless()
        defer {
            fixture.runtime.suspend()
            mount.close()
        }
        _ = try await visibleOwnedViewport(fixture, mount: mount, phase: "mount", bottom: false)
        let initial = try await initialRehideWindow(fixture, db: db, mount: mount)
        let current = try await revealRehideWindow(fixture, initial: initial, mount: mount)
        let encountered = try await encounterEarlierRehideGroup(fixture, initial: initial, revealed: current, mount: mount)
        let targets = Array(current.presentedIDs.prefix(2)), tail = try #require(current.presentedIDs.last)
        let witness = OwnedRehideWitness()
        autoreleasepool { witness.capture(in: mount.host, pair: targets, tail: tail) }
        try #require(witness.pairPresent)
        let bottom = try await rehideBottom(fixture, mount: mount, phase: "owned-before")
        autoreleasepool { witness.capture(in: mount.host, pair: targets, tail: tail) }
        try #require(witness.retained?.window === mount.window)
        let evidence = try rehideEvidence(fixture, db: db, confirmedBottom: bottom.isAtPhysicalBottom)
        let baseline = Array(initial.canonicalIDs.prefix(initial.hiddenPrefixCount))
        let candidate = try #require(current.idleRehideCandidate(canonical: fixture.canonical, evidence: evidence,
            baselineHiddenIDs: baseline, authorizedGroupIDs: encountered))
        let scene = WorkspaceRenderedRowsPresentation(ownerID: lease.ownerID)
        let images = ChatImagePathExtractionCache(resolve: { _, _ in nil })
        for message in raw where targets.contains(message.id) || message.id == tail {
            _ = scene.row(for: message, at: RenderedMessageKey(sessionID: chat, pairIndex: 0),
                          projectRoot: root.path, imagePaths: images)
        }
        let before = scene.store.occupancy(sessionID: chat)
        let release = try await ownedRelease(fixture, mount: mount, bridge: bridge, current: current,
                                             candidate: candidate, baseline: baseline)
        try #require(release.removedIDs == targets && !witness.bothReleased)
        let interact = release.interactionID
        func releaseNow(_ id: UUID, protected: Set<String> = []) -> PassiveLazyIdleDerivativeRelease.Counts? {
            release.release(current: fixture.publication, window: candidate, currentInteractionID: id,
                protectedRawIDs: protected, native: fixture.runtime, ledger: fixture.ledger,
                pool: pool, authorization: lease.returnAuthorization, scene: scene)
        }
        #expect(releaseNow(UUID()) == nil)
        #expect(releaseNow(interact, protected: Set(targets)) == nil)
        let result = try #require(releaseNow(interact))
        #expect(result.nativeViews == 2 && result.derivedRows == 2)
        #expect(releaseNow(interact) == .init(nativeViews: 0, derivedRows: 0))
        let after = scene.store.occupancy(sessionID: chat)
        #expect(before.rows == 3 && after.rows == 1 && after.displayTextUTF8Bytes < before.displayTextUTF8Bytes)
        let deadline = ContinuousClock.now + .seconds(3)
        while !witness.bothReleased && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(8)) }
        #expect(witness.bothReleased && witness.retained?.window === mount.window)
        for id in targets {
            #expect(pool.occupancy(receipt: .init(display: fixture.baseScope.owner, messageID: id)) == 0)
        }
        try fixture.publish(current)
        _ = try await encounterEarlierRehideGroup(fixture, initial: initial, revealed: current, mount: mount)
        let remounted = OwnedRehideWitness()
        remounted.capture(in: mount.host, pair: targets, tail: tail)
        #expect(remounted.pairPresent)
        #expect(fixture.runtime.registry.ownedText.admits(
            fixture.runtime.registry.ownedText.offer(stamp: release.publication.stamp, rowID: tail)) == false)
        #expect(bridge.messageCount(sessionId: chat) == 300 && fixture.publication.rawIDs == raw.map(\.id))
    }

    private func ownedRelease(_ fixture: IdleRehideFixture, mount: Mount, bridge: DatabaseBridge,
                              current: PassiveChatPresentationWindow, candidate: PassiveChatPresentationWindow,
                              baseline: [String]) async throws -> PassiveLazyIdleDerivativeRelease {
        let old = fixture.publication, owner = old.scope.owner
        let source = PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge)
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: old.scope.projectRoot,
            sessionDirectory: old.scope.projectRoot, hydrationVisitID: old.scope.hydrationVisitID,
            sourceRevision: old.stamp.sourceRevision)
        let opening = try #require(try source.open(scope: scope))
        let trim = PassiveLazyResidentTailTrim(), registry = fixture.runtime.registry, ledger = fixture.ledger
        _ = try await visibleOwnedViewport(fixture, mount: mount, phase: "before-arm", bottom: true)
        let ticket = try #require(trim.armIdleRehide(currentWindow: current, candidate: candidate,
            old: old, registry: registry, ledger: ledger))
        try #require(trim.mayPublish(id: ticket, old: old, registry: registry, ledger: ledger))
        try fixture.publish(candidate)
        let last = try #require(fixture.publication.displayedIDs.last)
        _ = try await rehideSettled(fixture, mount: mount, rowID: last, phase: "owned-after") { $0.rowVisible }
        let observed = try await visibleOwnedViewport(fixture, mount: mount, phase: "published", bottom: true)
        let accepted = trim.acknowledgeIdleRehide(id: ticket, new: fixture.publication, registry: registry, ledger: ledger)
        let acknowledgement = try #require(accepted.1)
        let ids = try #require(acknowledgement.exactHiddenIDs(current: fixture.publication,
                                                             registry: registry, ledger: ledger))
        let viewport = try #require(registry.observedViewportReceipt(stamp: fixture.publication.stamp,
            presentedIDs: fixture.publication.displayedIDs, ledger: ledger))
        try #require(viewport == observed)
        return .init(acknowledgement: acknowledgement, publication: fixture.publication, source: source,
            opening: opening, scope: scope, removedIDs: ids, baselineHiddenRawIDs: baseline,
            interactionID: UUID(), viewport: viewport)
    }

    private func visibleOwnedViewport(_ fixture: IdleRehideFixture, mount: Mount, phase: String,
                                      bottom: Bool) async throws -> PassiveLazyViewportReceipt {
        let publication = fixture.publication, registry = fixture.runtime.registry, ledger = fixture.ledger
        let window = mount.window
        let limit = ContinuousClock.now + (phase == "published" ? Duration.milliseconds(350) : .seconds(3))
        var previous: PassiveLazyViewportReceipt?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if let receipt = registry.observedViewportReceipt(stamp: publication.stamp,
                    presentedIDs: publication.displayedIDs, ledger: ledger),
               receipt.isScrollable, !bottom || receipt.isAtPhysicalBottom,
               ledger.currentLazyNativeScroll(lease: receipt.lease)?.window === window {
                if previous == receipt { return receipt }
                previous = receipt
            } else {
                previous = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < limit
        let lease = ledger.activeLease
        let scalar = lease.flatMap { ledger.currentLazyViewport(lease: $0) }
        let seen = publication.displayedIDs.filter {
            registry.sample(rowID: $0, stamp: publication.stamp, ledger: ledger) != nil
        }.count
        let onScreen = window.screen.map { window.frame.intersects($0.frame) } ?? false
        print("P01 owned phase=\(phase) visible=\(window.isVisible) occlusion=\(window.occlusionState.rawValue)"
            + " onscreen=\(onScreen) scalarVisible=\(scalar?.sample.isWindowVisibleOnScreen == true)"
            + " bottom=\(scalar?.sample.isAtPhysicalBottom == true) currentStamp=\(registry.stamp == publication.stamp)"
            + " visibleRows=\(seen) activeLease=\(lease != nil)")
        throw OwnedViewportError.missingVisibleWindow
    }

    private enum OwnedViewportError: Error { case missingVisibleWindow }
}
