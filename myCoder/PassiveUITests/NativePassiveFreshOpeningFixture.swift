import AppKit
import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import Observation
import SwiftUI
import MyCoderServices
@testable import MyCoderUI

/// Reuses the same native TextKit row, feed layout and opening signal as the
/// first-visible-text test. Only passive fixture rows and a local marker are
/// mounted; no AppState, MessageStore, global bridge registration or focus.
extension NativePassiveStructuralFirstFrameTests {
    @MainActor @Observable
    final class FreshNativeFixture {
        let rows: [Row]
        let stamp: PassiveEagerRevealAnchorController.Stamp
        var lastGrowth: CGFloat = 0
        @ObservationIgnored let ledger = PassiveChatRemountLedger()
        @ObservationIgnored let controller = PassiveEagerRevealAnchorController()
        @ObservationIgnored var packets: [PassiveEagerAnchorFramePacket] = []

        init(rows: [Row], stamp: PassiveEagerRevealAnchorController.Stamp) {
            self.rows = rows
            self.stamp = stamp
        }

        var scope: PassiveChatRemountLedger.Scope? {
            .init(sceneID: stamp.owner.windowID, chatID: stamp.owner.chatID, projectRoot: stamp.projectRoot)
        }
    }

    struct FreshNativeContent: View {
        let fixture: FreshNativeFixture
        @State private var viewportHeight = NativePassiveStructuralFirstFrameTests.viewportHeight

        var body: some View {
            let stamp = fixture.stamp
            let ids = fixture.rows.map { $0.id }
            ScrollView {
                ChatFeedStackLayout.make(usesEagerStack: true, viewportHeight: viewportHeight,
                    loadingIndicator: { EmptyView() }, rows: {
                        ForEach(fixture.rows) { row in
                            SelectableMarkdownTextView(text: row.text, fontSize: 14, projectRoot: stamp.projectRoot,
                                appearance: NativePassiveStructuralFirstFrameTests.appearance)
                                .frame(width: 500, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, row.id == ids.last ? fixture.lastGrowth : 0)
                                .id(row.id)
                                .chatRowFrameReporter(id: row.id, isUser: false, passiveAnchorStamp: stamp)
                        }
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    })
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.scope,
                        revealController: fixture.controller, revealOwner: stamp.owner)
                        .allowsHitTesting(false).accessibilityHidden(true))
                    .passiveEagerAnchorContentExtent(stamp: stamp)
                    .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                        fixture.packets = packets
                        DispatchQueue.main.async {
                            guard fixture.stamp == stamp, fixture.packets == packets else { return }
                            _ = fixture.controller.publishFrames(packets, stamp: stamp, presentedIDs: ids)
                        }
                    }
            }
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                priorNativeTailEligible: fixture.ledger.allowsInitialTail(for: fixture.scope),
                onUserScroll: { fixture.controller.cancel() }))
            .environment(\.interfaceFontScale, 1)
            .environment(\.codeDisplaySettings, CodeDisplaySettings())
            .environment(\.colorScheme, .light)
            .environment(\.layoutDirection, .leftToRight)
        }
    }

    @Test("Fresh same-read first body: last ten requests retain native glyph, anchor and one-pixel veto")
    func freshSameReadFirstBody() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = fixtureRoot()
        let session = UUID().uuidString
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        try seed(.init(name: "fresh60", total: 60, longResponse: false, expectedHidden: 40),
                 session: session, root: root, db: db, unfinishedLast: true)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: session, displayGeneration: UUID())
        let scope = PassiveFreshOpeningIntent.Scope(owner: owner, projectRoot: root.path,
                                                     hydrationVisitID: UUID(), openingID: UUID())
        let sourceRevision = UUID()
        let ready = PassiveFreshOpeningIntent.Conditions(
            isLocal: true, hasCachedOrMergedRows: false, hasPublishedNonemptyBody: false,
            hasInteraction: false, hasFocusOrSeek: false, hasLiveOrUnsavedRows: false)
        var intent = PassiveFreshOpeningIntent()
        let begun = intent.begin(scope: scope, previousVisitID: nil, conditions: ready)
        try #require(begun)
        let read = bridge.loadPassiveOpeningTail(sessionId: session, take: ChatWindowLogic.initialTail)
        let raw = read.messages
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let generation = try #require(db.startupReadReceipt)
        let completed = intent.complete(scope: scope, sourceRevision: sourceRevision)
        try #require(completed)
        let candidateProof = intent.consume(scope: scope, sourceRevision: sourceRevision, conditions: ready,
            eager: true, databaseGeneration: generation, read: read, raw: raw, canonical: canonical,
            protectedRawIDs: [])
        let proof = try #require(candidateProof)
        let evidence = try #require(Window.Evidence.validatedFreshOpening(
            proof: proof, canonical: canonical, scope: scope, sourceRevision: sourceRevision,
            databaseGeneration: generation))
        #expect(!evidence.confirmedBottom)
        let candidate = Window(canonical: canonical, evidence: evidence)
        let presented = candidate.presentation(canonical: canonical, owner: owner)
        #expect(raw.count == 60 && canonical.count == 60)
        #expect(presented.count == 20 && presented.messages.filter { $0.role == .user }.count == 10)
        #expect(presented.messages.map { $0.id } == raw.suffix(20).map { $0.id })
        #expect(presented.messages.first?.role == .user && presented.messages.last?.isFinished == false)
        #expect(presented.messages.contains { $0.content.contains("Synthetic error response") })
        let full = canonical.messages.map { Row(id: $0.id, text: $0.content) }
        let tail = presented.messages.map { Row(id: $0.id, text: $0.content) }
        let latest = try #require(tail.last)
        let baselineOwner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: session, displayGeneration: UUID())
        let baseline = FreshNativeFixture(rows: full, stamp: .init(owner: baselineOwner, revision: UUID(),
            layoutRevision: sourceRevision, projectRoot: root.path))
        let baselineMount = Mount(FreshNativeContent(fixture: baseline))
        defer { baselineMount.close() }
        let before = try await settledFresh(baseline, latest: latest, mount: baselineMount)

        // The candidate's first body contains only the real precomputed
        // same-read suffix. There is no prior viewport or full initial mount.
        let fresh = FreshNativeFixture(rows: tail, stamp: .init(owner: owner, revision: candidate.revision,
            layoutRevision: sourceRevision, projectRoot: root.path))
        let freshMount = Mount(FreshNativeContent(fixture: fresh))
        defer { freshMount.close() }
        let after = try await settledFresh(fresh, latest: latest, mount: freshMount)
        let pixel = 1 / freshMount.window.backingScaleFactor
        #expect(before.geometry.mountedRows == 60 && after.geometry.mountedRows == 20)
        // Same-read evidence was explicitly not physical bottom authority.
        // The first actual native receipt supplies that separate fact.
        #expect(after.anchor.isAtPhysicalBottom && after.anchor.visibleIDs.contains(latest.id))
        #expect(PassiveStructuralPanelRuntime.freshInitialNativeBottomConfirmed(
            controller: fresh.controller, stamp: fresh.stamp, presentedIDs: tail.map { $0.id }))
        #expect(before.geometry.visibleIDs == after.geometry.visibleIDs)
        #expect(before.anchor.rowID == after.anchor.rowID && before.anchor.visibleIDs == after.anchor.visibleIDs)
        #expect(abs(before.geometry.latestY - after.geometry.latestY) < pixel)
        #expect(abs(before.geometry.latestHeight - after.geometry.latestHeight) < pixel)
        #expect(leaves(in: freshMount.host).allSatisfy { view in tail.contains { $0.text == view.textStorage?.string } })

        // Independently prove a pending full-to-suffix trim is vetoed at the
        // original native publication when the reader moves one physical pixel.
        let baselineScroll = try #require(latestVisible(latest, in: baselineMount)?.2)
        let trimStamp = PassiveEagerRevealAnchorController.Stamp(owner: baselineOwner, revision: UUID(),
            layoutRevision: sourceRevision, projectRoot: root.path)
        let tailIDs = tail.map { $0.id }
        #expect(baseline.controller.arm(before.anchor, newStamp: trimStamp,
                                        expectedPresentedIDs: tailIDs, allowBottom: true))
        try moveOnePhysicalPixelAboveBottom(baselineScroll, window: baselineMount.window)
        #expect(!baseline.controller.mayPublishArmed(newStamp: trimStamp, expectedPresentedIDs: tailIDs))
        #expect(baseline.rows.count == 60 && leaves(in: baselineMount.host).count == 60)

        // A fresh pretrimmed feed must also consume its native initial anchor.
        // Once the reader moves a pixel up, late +80 row growth cannot pull it
        // to the tail before the application's existing follow gate can run.
        let freshScroll = try #require(latestVisible(latest, in: freshMount)?.2)
        try moveOnePhysicalPixelAboveBottom(freshScroll, window: freshMount.window)
        let reading = try #require(nativeOffsets(freshScroll))
        #expect(reading.maximum - reading.offset >= pixel)
        let awayAnchor = try #require(fresh.controller.visibleAnchor(stamp: fresh.stamp, presentedIDs: tailIDs))
        // The same exact stamped/native publication exists, but it cannot
        // acknowledge a fresh initial tail after one physical pixel of movement.
        #expect(!awayAnchor.isAtPhysicalBottom)
        #expect(!PassiveStructuralPanelRuntime.freshInitialNativeBottomConfirmed(
            controller: fresh.controller, stamp: fresh.stamp, presentedIDs: tailIDs))
        fresh.lastGrowth = 80
        let deadline = ContinuousClock.now + .seconds(4)
        var grown: (offset: CGFloat, maximum: CGFloat)?
        repeat {
            freshMount.host.layoutSubtreeIfNeeded()
            freshMount.window.displayIfNeeded()
            if let current = nativeOffsets(freshScroll), current.maximum >= reading.maximum + 79 {
                grown = current
                break
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        let result = try #require(grown)
        #expect(abs(result.offset - reading.offset) < pixel)
        #expect(result.maximum - result.offset >= pixel)
        let stored = try db.getMessagesBySession(sessionId: session)
        #expect(stored.map { $0.id } == raw.map { $0.id })
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    private func settledFresh(_ fixture: FreshNativeFixture, latest: Row, mount: Mount) async throws
        -> (geometry: Geometry, anchor: PassiveEagerRevealAnchorController.Anchor) {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: Geometry?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let current = geometry(fixture.rows, latest: latest, mount: mount),
               let anchor = fixture.controller.visibleAnchor(stamp: fixture.stamp,
                   presentedIDs: fixture.rows.map { $0.id }), anchor.isAtPhysicalBottom {
                if previous == current { return (current, anchor) }
                previous = current
            } else { previous = nil }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        throw FreshUnsettled.geometry
    }

    private enum FreshUnsettled: Error { case geometry }

    private func nativeOffsets(_ scroll: NSScrollView) -> (offset: CGFloat, maximum: CGFloat)? {
        guard let document = scroll.documentView else { return nil }
        let visible = document.convert(scroll.contentView.bounds, from: scroll.contentView)
        let offset = document.isFlipped ? visible.minY - document.bounds.minY : document.bounds.maxY - visible.maxY
        let maximum = ChatScrollMath.maxOffset(contentHeight: document.bounds.height, viewportHeight: visible.height)
        return (offset, maximum)
    }

    private func moveOnePhysicalPixelAboveBottom(_ scroll: NSScrollView, window: NSWindow) throws {
        let current = try #require(nativeOffsets(scroll))
        let document = try #require(scroll.documentView)
        let clip = scroll.contentView
        let pixel = 1 / window.backingScaleFactor
        try #require(document.isFlipped == clip.isFlipped && current.maximum >= pixel)
        let sign: CGFloat = document.isFlipped ? 1 : -1
        let desired = current.maximum - pixel
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + sign * (desired - current.offset)))
        scroll.reflectScrolledClipView(clip)
    }

}
