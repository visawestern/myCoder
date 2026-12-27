import AppKit
import Foundation
import Observation
import SQLite
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// Explicit component-level reservation proof, not a five-minute timer or
/// automatic eviction. The native views are offscreen/non-key, so this test
/// makes no claim about compositor visibility or user-profile data.
@MainActor @Observable
final class IdleRehideFixture {
    let baseScope: PassiveLazyPrependRuntime.Scope
    let capture: PassiveChatDisplayCapture
    let raw: [Message]
    let canonical: ChatFeedSnapshot
    let sourceRevision: UUID
    var feed: ChatFeedSnapshot
    var publication: PassiveLazyPrependRuntime.Publication
    @ObservationIgnored let runtime: PassiveLazyPrependRuntime
    @ObservationIgnored let ledger: PassiveChatRemountLedger
    @ObservationIgnored var correctionProxyCount = 0

    init(raw: [Message], chat: String, projectRoot: String, sceneID: UUID = UUID()) throws {
        let owner = ChatTurnDisplayPolicy.Owner(windowID: sceneID, chatID: chat, displayGeneration: UUID())
        let scope = PassiveLazyPrependRuntime.Scope(owner: owner, projectRoot: projectRoot, hydrationVisitID: UUID())
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        let source = UUID()
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        self.baseScope = scope
        self.capture = .init(chatID: chat, projectRoot: projectRoot)
        self.raw = raw
        self.canonical = canonical
        self.sourceRevision = source
        self.runtime = runtime
        self.ledger = ledger
        self.feed = canonical
        self.publication = try #require(runtime.stageBody(scope: scope, sourceRevision: source,
            rawIDs: raw.map(\.id), displayedIDs: canonical.messages.map(\.id), ledger: ledger))
    }

    var remountScope: PassiveChatRemountLedger.Scope? {
        .init(sceneID: baseScope.owner.windowID, chatID: baseScope.owner.chatID, projectRoot: baseScope.projectRoot)
    }

    func publish(_ window: PassiveChatPresentationWindow) throws {
        let next = window.presentation(canonical: canonical, owner: baseScope.owner)
        let staged = try #require(runtime.stageBody(scope: baseScope, sourceRevision: sourceRevision,
            rawIDs: raw.map(\.id), displayedIDs: next.messages.map(\.id), ledger: ledger,
            structuralWindow: window))
        publication = staged
        feed = next
    }
}

@MainActor
private struct IdleRehideLeaf: SwiftUI.View, Equatable {
    let id: String
    let height: CGFloat
    let renderText: Bool
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.height == rhs.height && lhs.renderText == rhs.renderText
    }
    var body: some SwiftUI.View {
        NativePassiveEagerRevealControllerTests.Marker(id: id).frame(width: 240, height: height)
            .overlay {
                if renderText { SelectableMarkdownTextView(text: id, fontSize: 12) }
            }
    }
}

@MainActor
struct IdleRehideContent: SwiftUI.View {
    let fixture: IdleRehideFixture
    var renderText = false
    @State private var viewportHeight = NativePassiveEagerRevealControllerTests.viewportHeight

    var body: some SwiftUI.View {
        let publication = fixture.publication, feed = fixture.feed
        ScrollViewReader { proxy in
            ScrollView {
                PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                    capture: fixture.capture, boundOwner: nil, lazyOwnerStamp: publication.stamp,
                    loadingIndicator: { EmptyView() }, rows: {
                        PassiveChatFeedSurface.makeRows(feed: feed, frameStamp: nil,
                            lazyPrepend: (registry: fixture.runtime.registry, stamp: publication.stamp),
                            confirmedChatID: { fixture.capture.chatID }, separator: { _ in Color.clear.frame(height: 1) },
                            row: { message, _ in
                                IdleRehideLeaf(id: message.id, height: message.role == .user ? 28 : 48, renderText: renderText)
                            })
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    })
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.remountScope)
                        .allowsHitTesting(false).accessibilityHidden(true))
            }
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                onUserScroll: { fixture.runtime.noteInteraction(expectedScope: publication.scope) }))
            .environment(\.passiveTextPoolOwnerID, fixture.baseScope.owner.windowID)
            .onChange(of: publication.stamp) { _, _ in
                fixture.runtime.issueProxy(for: publication, proxy: { id, anchor in
                    fixture.correctionProxyCount += 1
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
                })
            }
        }
    }
}

/// A manually seeded detached sibling of the real geometry fixture. It
/// proves scoped derived eviction only when an exact native ack is supplied;
/// it does not assert that shrinking a LazyVStack dismantles its views.
@MainActor
private final class IdleRehideDetachedProbe {
    let pool = RenderedTextViewPool()
    lazy var lease = pool.createSceneLease()
    private lazy var scene = WorkspaceRenderedRowsPresentation(ownerID: lease.ownerID)
    private let imagePaths = ChatImagePathExtractionCache(resolve: { _, _ in nil })
    private let key = MarkdownAttributedStringBuilder.RenderKey(
        text: "fictional lazy detached layout", fontSize: 14, textColorRGBA: 0xFFFFFFFF,
        isLight: false, lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
        codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
    private weak var detachedTarget: PathClickTextView?
    private weak var retainedSibling: PathClickTextView?
    private weak var unpooledControl: PathClickTextView?
    // Give Swift Testing only scalar lifetime checks. Capturing the native
    // view itself in a #require/#expect expression can prolong its lifetime.
    private var targetIsAlive: Bool { detachedTarget != nil }
    private var siblingIsAlive: Bool { retainedSibling != nil }
    private var unpooledIsAlive: Bool { unpooledControl != nil }
    private var targetIsDetached: Bool {
        guard let target = detachedTarget else { return false }
        return target.superview == nil && target.window == nil
    }

    private func seedRow(_ row: Message, owner: ChatTurnDisplayPolicy.Owner,
                         projectRoot: String, cutoff: ContinuousClock.Instant,
                         trackTarget: Bool) {
        let pair = RenderedMessageKey(sessionID: owner.chatID, pairIndex: 0)
        _ = scene.row(for: row, at: pair, projectRoot: projectRoot, imagePaths: imagePaths)
        let view = PathClickTextView()
        pool.enqueue(view, key: key, authorization: lease.returnAuthorization, returnedAt: cutoff,
                     rowReceipt: .init(display: owner, messageID: row.id))
        if trackTarget {
            detachedTarget = view
        } else {
            retainedSibling = view
        }
    }

    func seed(_ fixture: IdleRehideFixture, removed: String, retained: String,
              cutoff: ContinuousClock.Instant) throws {
        let owner = fixture.baseScope.owner
        let removedRow = try #require(fixture.raw.first(where: { $0.id == removed }))
        let retainedRow = try #require(fixture.raw.first(where: { $0.id == retained }))
        try #require(removedRow.role == .assistant)
        autoreleasepool {
            let unpooled = PathClickTextView()
            unpooledControl = unpooled
            seedRow(removedRow, owner: owner, projectRoot: fixture.baseScope.projectRoot,
                    cutoff: cutoff, trackTarget: true)
            seedRow(retainedRow, owner: owner, projectRoot: fixture.baseScope.projectRoot,
                    cutoff: cutoff, trackTarget: false)
        }
        try #require(targetIsDetached && siblingIsAlive)
        #expect(scene.store.occupancy(sessionID: owner.chatID).rows == 2)
    }

    func expectUnreleased(owner: ChatTurnDisplayPolicy.Owner, id: String) {
        #expect(pool.occupancy(receipt: .init(display: owner, messageID: id)) == 1)
        #expect(targetIsAlive && siblingIsAlive)
        #expect(scene.store.occupancy(sessionID: owner.chatID).rows == 2)
    }

    func assertExplicitRelease(owner: ChatTurnDisplayPolicy.Owner, ids: [String], removed: String,
                               retained: String, cutoff: ContinuousClock.Instant) {
        let authorization = lease.returnAuthorization
        let detached = autoreleasepool {
            pool.releaseDetachedRows(display: owner, authorizedMessageIDs: Set(ids),
                                     returnedAtOrBefore: cutoff, authorization: authorization)
        }
        #expect(detached.releasedViewCount == 1)
        #expect(detached.scopedRows == [.init(display: owner, messageID: removed)])
        #expect(scene.releaseDetachedRows(detached, expectedOwner: owner,
                                          pool: pool, authorization: authorization) == 1)
        #expect(scene.store.occupancy(sessionID: owner.chatID).rows == 1)
        #expect(pool.occupancy(receipt: .init(display: owner, messageID: retained)) == 1)
        let pair = RenderedMessageKey(sessionID: owner.chatID, pairIndex: 0)
        #expect(scene.store.record(for: pair)?.rows[RenderedCacheID(retained)] != nil)
    }

    func assertReclaimedNativeLifetimes() async throws {
        // AppKit may finalize a native view on a later main-actor turn.
        // Isolate this bounded wait from the preceding geometry/epoch test.
        let deadline = ContinuousClock.now + .seconds(4)
        while (targetIsAlive || unpooledIsAlive), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!unpooledIsAlive, "The never-pooled control must deallocate")
        #expect(!targetIsAlive, "The released native view must actually deallocate")
        #expect(siblingIsAlive, "The retained sibling must remain alive")
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Actual lazy resident reveal can be explicitly re-hidden at the exact bottom; pixel and remount veto old tickets")
    func lazyResidentIdleRehideReservation() async throws {
        try await AppLog.$failureSink.withValue({ _ in
            Issue.record("Unexpected synthetic idle rehide fixture database failure")
        }) {
            try await exerciseLazyResidentIdleRehideReservation()
        }
    }

    private func exerciseLazyResidentIdleRehideReservation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lazy-rehide-" + UUID().uuidString)
        let chat = "synthetic-lazy-rehide"
        let db = try makeRehideDatabase(chat: chat, root: root.path)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let raw = bridge.loadMessageTail(sessionId: chat, take: ChatWindowLogic.initialTail)
        try #require(raw.count == 60 && raw.allSatisfy(\.isFinished) && bridge.messageCount(sessionId: chat) == 300)
        let detached = IdleRehideDetachedProbe()
        let fixture = try IdleRehideFixture(raw: raw, chat: chat, projectRoot: root.path,
                                           sceneID: detached.lease.ownerID)
        let firstMount = Mount(IdleRehideContent(fixture: fixture))
        var firstClosed = false
        ChatScrollBridge.shared.detach()
        defer {
            fixture.runtime.suspend()
            ChatScrollBridge.shared.detach()
            if !firstClosed { firstMount.close() }
        }
        let initial = try await initialRehideWindow(fixture, db: db, mount: firstMount)
        let revealed = try await revealRehideWindow(fixture, initial: initial, mount: firstMount)
        let encountered = try await encounterEarlierRehideGroup(fixture, initial: initial, revealed: revealed, mount: firstMount)
        let bottom = try await rehideBottom(fixture, mount: firstMount, phase: "after-reveal")
        let evidence = try rehideEvidence(fixture, db: db, confirmedBottom: bottom.isAtPhysicalBottom)
        let baseline = Array(initial.canonicalIDs.prefix(initial.hiddenPrefixCount))
        let candidate = try #require(revealed.idleRehideCandidate(canonical: fixture.canonical, evidence: evidence,
            baselineHiddenIDs: baseline, authorizedGroupIDs: encountered))
        #expect(candidate.presentedIDs == initial.presentedIDs && candidate.revision != initial.revision)
        let trim = PassiveLazyResidentTailTrim()
        try proveRehidePixelVeto(fixture, current: revealed, candidate: candidate, trim: trim, mount: firstMount)
        try await proveForeignRehideVeto(fixture, current: revealed, candidate: candidate, trim: trim)
        _ = try await rehideBottom(fixture, mount: firstMount, phase: "after-foreign")

        let old = fixture.publication
        let oldLast = try #require(old.displayedIDs.last)
        let oldSample = try #require(fixture.runtime.registry.sample(rowID: oldLast,
            stamp: old.stamp, ledger: fixture.ledger))
        let stale = try #require(trim.armIdleRehide(currentWindow: revealed, candidate: candidate, old: old,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        // Actual old native window is retired, and a distinct window mounts
        // exactly the same structural body under a new real local lease.
        firstMount.close()
        firstClosed = true
        let replacement = Mount(IdleRehideContent(fixture: fixture))
        defer { replacement.close() }
        let renewed = try await rehideBottom(fixture, mount: replacement, phase: "remount")
        #expect(renewed.lease != oldSample.lease)
        #expect(!fixture.runtime.registry.isAttached(sample: oldSample, ledger: fixture.ledger))
        #expect(!trim.mayPublish(id: stale, old: old, registry: fixture.runtime.registry, ledger: fixture.ledger))
        #expect(fixture.publication.displayedIDs == revealed.presentedIDs)
        try await publishVerifiedRehide(fixture, current: revealed, candidate: candidate,
                                        trim: trim, mount: replacement, detached: detached)
        #expect(fixture.publication.rawIDs == raw.map(\.id) && fixture.publication.stamp.sourceRevision == fixture.sourceRevision)
        #expect(fixture.publication.displayedIDs == initial.presentedIDs && fixture.correctionProxyCount == 1)
        #expect(bridge.messageCount(sessionId: chat) == 300 && db.startupReadReceipt == generation)
        #expect(bridge.loadMessageTail(sessionId: chat, take: ChatWindowLogic.initialTail).map(\.id) == raw.map(\.id))
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(ChatScrollBridge.shared.prependAnchor == nil && ChatScrollBridge.shared.prependRowAnchor == nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        try await provePublishedPixelVeto(fixture, current: revealed, candidate: candidate, trim: trim, mount: replacement)
    }

    func makeRehideDatabase(chat: String, root: String) throws -> DatabaseManager {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        try db.insertProject(id: "fixture", name: "Fixture", path: root)
        try db.insertSession(id: chat, projectId: "fixture", title: "Fixture", directory: root)
        for index in 0..<150 {
            try db.insertMessage(id: "idle-u\(index)", sessionId: chat, role: "user", content: "Question")
            try db.insertMessage(id: "idle-a\(index)", sessionId: chat, role: "assistant", content: "Answer")
        }
        return db
    }

    func rehideEvidence(_ fixture: IdleRehideFixture, db: DatabaseManager,
                                confirmedBottom: Bool) throws -> PassiveChatPresentationWindow.Evidence {
        let request = try #require(PassiveStructuralSpanReceipt.capture(raw: fixture.raw, displayed: fixture.canonical,
            owner: fixture.baseScope.owner, projectRoot: fixture.baseScope.projectRoot,
            revision: fixture.sourceRevision, protectedIDs: []))
        let span = try #require(try db.readLocalDisplayHistorySpan(sessionID: fixture.baseScope.owner.chatID,
            userAnchorCount: fixture.raw.lazy.filter { $0.role == .user }.count))
        let receipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
            span: span, requested: request, current: request))
        return try #require(PassiveChatPresentationWindow.Evidence.validated(receipt: receipt,
            canonical: fixture.canonical, owner: fixture.baseScope.owner, projectRoot: fixture.baseScope.projectRoot,
            sourceRevision: fixture.sourceRevision, protectedDisplayIDs: [],
            confirmedBottom: confirmedBottom, searchingOrSeeking: false))
    }

    /// Failure-only synthetic native diagnostic. Normal waits/actions and
    /// acceptance predicates are identical to the existing component fixture.
    func rehideSettled(_ fixture: IdleRehideFixture, mount: Mount, rowID: String,
                               phase: String, matches: (Geometry) -> Bool) async throws -> Geometry {
        do {
            return try await settled(mount, rowID: rowID, matches: matches)
        } catch {
            let stamp = fixture.publication.stamp
            let lease = fixture.ledger.activeLease
            let scalar = lease.flatMap { fixture.ledger.currentLazyViewport(lease: $0) }
            let sample = fixture.runtime.registry.sample(rowID: rowID, stamp: stamp, ledger: fixture.ledger)
            let anchor = fixture.runtime.registry.visibleAnchor(stamp: stamp, ledger: fixture.ledger)
            let physical = scalar.map {
                "offset=\($0.sample.offsetY) max=\($0.sample.maxOffsetY) scale=\($0.sample.scale) epoch=\($0.epoch)"
            } ?? "no scalar"
            let target = sample.map { "\($0.rowID) y=\($0.viewportY)" } ?? "not realized/intersecting"
            let first = anchor.map { "\($0.rowID) y=\($0.viewportY)" } ?? "none"
            print("lazy-rehide geometry failure phase=\(phase) target=\(rowID) "
                + "displayed=\(fixture.publication.displayedIDs.count) raw=\(fixture.publication.rawIDs.count) "
                + "scrolls=\(scrolls(in: mount.host).count) lease=\(lease != nil) currentStamp=\(fixture.runtime.registry.stamp == stamp) "
                + "\(physical) actualTarget=\(target) first=\(first)")
            throw error
        }
    }

    private enum RehideNativeGeometryError: Error { case unavailable }

    /// - Input: the actual synthetic local mount, not a guessed row position.
    /// - Output: stable measured native clip geometry from this exact window.
    /// - What: used only for explicit test reader setup, never to correct an issued production transition.
    /// - Dependencies: active remount lease, current native mapping and scalar receipt.
    private func rehideMeasuredClip(_ fixture: IdleRehideFixture, mount: Mount, phase: String)
        async throws -> (scroll: NSScrollView, sample: PassiveLazyViewportSample) {
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: PassiveLazyViewportSample?
        var previousEpoch: UInt64?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let lease = fixture.ledger.activeLease,
               let scroll = fixture.ledger.currentLazyNativeScroll(lease: lease), scroll.window === mount.window,
               let current = fixture.ledger.currentLazyViewport(lease: lease), current.sample.isScrollable {
                if previous == current.sample && previousEpoch == current.epoch { return (scroll, current.sample) }
                previous = current.sample
                previousEpoch = current.epoch
            } else {
                previous = nil
                previousEpoch = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        print("lazy-rehide measured clip unavailable phase=\(phase) scrolls=\(scrolls(in: mount.host).count)")
        throw RehideNativeGeometryError.unavailable
    }

    /// - Input: current actual native publication and optional exact row.
    /// - Output: stable intersecting production registry marker satisfying the predicate.
    /// - What: observe only, never move the viewport after a production reservation.
    /// - Dependencies: real local lease/window, exact body stamp and row markers.
    private func rehideNativeSample(_ fixture: IdleRehideFixture, mount: Mount, rowID: String? = nil,
                                    phase: String, matches: (PassiveLazyNativeRowSample) -> Bool)
        async throws -> PassiveLazyNativeRowSample {
        let stamp = fixture.publication.stamp
        let deadline = ContinuousClock.now + .seconds(5)
        var previous: PassiveLazyNativeRowSample?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            let registry = fixture.runtime.registry, ledger = fixture.ledger
            if fixture.publication.stamp == stamp, let lease = ledger.activeLease,
               let scroll = ledger.currentLazyNativeScroll(lease: lease), scroll.window === mount.window {
                let current: PassiveLazyNativeRowSample?
                if let rowID { current = registry.sample(rowID: rowID, stamp: stamp, ledger: ledger) }
                else { current = registry.visibleAnchor(stamp: stamp, ledger: ledger) }
                if let current, current.lease == lease, matches(current) {
                    if previous == current { return current }
                    previous = current
                } else { previous = nil }
            } else { previous = nil }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        let anchor = fixture.runtime.registry.visibleAnchor(stamp: stamp, ledger: fixture.ledger)
        let visible = anchor.map { "\($0.rowID) y=\($0.viewportY) offset=\($0.offsetY) max=\($0.maxOffsetY)" } ?? "none"
        print("lazy-rehide native marker failure phase=\(phase) target=\(rowID ?? "visible-anchor") actual=\(visible)")
        throw RehideNativeGeometryError.unavailable
    }

    func rehideBottom(_ fixture: IdleRehideFixture, mount: Mount, phase: String) async throws -> PassiveLazyNativeRowSample {
        let last = try #require(fixture.publication.displayedIDs.last)
        let measured = try await rehideMeasuredClip(fixture, mount: mount, phase: phase + "-measure")
        // This is explicit reader setup before reservation, or after an
        // already acknowledged transition. No test-owned recovery movement.
        try move(measured.scroll, from: measured.sample.offsetY, to: measured.sample.maxOffsetY)
        return try await rehideNativeSample(fixture, mount: mount, rowID: last, phase: phase + "-bottom") {
            $0.isAtPhysicalBottom
        }
    }

    func initialRehideWindow(_ fixture: IdleRehideFixture, db: DatabaseManager,
                                     mount: Mount) async throws -> PassiveChatPresentationWindow {
        let bottom = try await rehideBottom(fixture, mount: mount, phase: "initial")
        let evidence = try rehideEvidence(fixture, db: db, confirmedBottom: bottom.isAtPhysicalBottom)
        let window = PassiveChatPresentationWindow(canonical: fixture.canonical, evidence: evidence)
        try #require(window.hiddenPrefixCount == 40 && window.presentedIDs.count == 20)
        let trim = PassiveLazyResidentTailTrim()
        let ticket = try #require(trim.arm(window: window, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        try #require(trim.mayPublish(id: ticket, old: fixture.publication,
                                    registry: fixture.runtime.registry, ledger: fixture.ledger))
        try fixture.publish(window)
        _ = try await rehideSettled(fixture, mount: mount, rowID: bottom.rowID, phase: "initial-trim-body") { $0.rowVisible }
        let outcome = trim.acknowledge(id: ticket, new: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        try #require(outcome == .confirmed)
        return window
    }

    func revealRehideWindow(_ fixture: IdleRehideFixture, initial: PassiveChatPresentationWindow,
                                    mount: Mount) async throws -> PassiveChatPresentationWindow {
        let measured = try await rehideMeasuredClip(fixture, mount: mount, phase: "reveal-measure")
        let pixel = 1 / measured.sample.scale
        let nearTop = min(32, measured.sample.maxOffsetY - 2 * pixel)
        try #require(nearTop >= 0)
        // Explicit native user-like movement before reserving the production
        // reveal. Choose the actual intersecting marker, not an arbitrary ID
        // or a test-controlled proxy alignment.
        try move(measured.scroll, from: measured.sample.offsetY, to: nearTop)
        let reading = try await rehideNativeSample(fixture, mount: mount, phase: "reveal-reading") {
            !$0.isAtPhysicalBottom && $0.offsetY <= $0.viewportHeight
        }
        var completion: (UUID, Bool)?
        let reveal = try #require(fixture.runtime.beginResidentReveal(window: initial) { id, accepted in
            completion = (id, accepted)
        })
        try #require(fixture.runtime.mayPublishResidentReveal(reveal))
        try fixture.publish(reveal.window)
        // Only production's own proxy and native correction may move here.
        // Observe the exact same positive row marker and signed viewport Y.
        _ = try await rehideNativeSample(fixture, mount: mount, rowID: reading.rowID, phase: "reveal-after-body") {
            $0.lease == reading.lease && $0.mapping == reading.mapping
                && abs($0.viewportY - reading.viewportY) < pixel && !$0.isAtPhysicalBottom
        }
        let deadline = ContinuousClock.now + .milliseconds(650)
        while completion == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(8)) }
        try #require(completion?.0 == reveal.requestID && completion?.1 == true)
        #expect(reveal.window.hiddenPrefixCount == 38 && fixture.correctionProxyCount == 1)
        return reveal.window
    }

    func encounterEarlierRehideGroup(_ fixture: IdleRehideFixture, initial: PassiveChatPresentationWindow,
                                             revealed: PassiveChatPresentationWindow, mount: Mount) async throws -> Set<String> {
        let earlier = try #require(revealed.presentedIDs.first)
        let measured = try await rehideMeasuredClip(fixture, mount: mount, phase: "encounter-measure")
        // The preceding production reveal has already acknowledged. This is
        // the next explicit reader input, physically viewing its earlier row.
        try move(measured.scroll, from: measured.sample.offsetY, to: 0)
        let native = try await rehideNativeSample(fixture, mount: mount, rowID: earlier, phase: "encounter-earlier") {
            !$0.isAtPhysicalBottom && abs($0.offsetY) < 1 / $0.scale
        }
        let groups = try #require(revealed.visibleEarlierGroupAnchors(
            baselineHiddenIDs: Array(initial.canonicalIDs.prefix(initial.hiddenPrefixCount)),
            actualVisibleIDs: [native.rowID]))
        try #require(groups == [earlier])
        return groups
    }

    private func proveRehidePixelVeto(_ fixture: IdleRehideFixture, current: PassiveChatPresentationWindow,
                                      candidate: PassiveChatPresentationWindow, trim: PassiveLazyResidentTailTrim,
                                      mount: Mount) throws {
        let old = fixture.publication, last = try #require(fixture.publication.displayedIDs.last)
        let bottom = try #require(fixture.runtime.registry.sample(rowID: last, stamp: old.stamp, ledger: fixture.ledger))
        let state = try #require(fixture.ledger.currentLazyViewport(lease: bottom.lease))
        let ticket = try #require(trim.armIdleRehide(currentWindow: current, candidate: candidate, old: old,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / bottom.scale
        try move(scroll, from: bottom.offsetY, to: bottom.maxOffsetY - pixel)
        let away = try #require(fixture.ledger.currentLazyViewport(lease: bottom.lease))
        try #require(!away.sample.isAtPhysicalBottom && away.epoch != state.epoch)
        try move(scroll, from: away.sample.offsetY, to: bottom.maxOffsetY)
        let returned = try #require(fixture.ledger.currentLazyViewport(lease: bottom.lease))
        try #require(returned.sample.isAtPhysicalBottom && returned.epoch != state.epoch)
        #expect(!trim.mayPublish(id: ticket, old: old, registry: fixture.runtime.registry, ledger: fixture.ledger))
        #expect(fixture.publication.displayedIDs == current.presentedIDs)
    }

    /// Real same-window motion between body publication and delayed acknowledgement.
    private func provePublishedPixelVeto(_ fixture: IdleRehideFixture, current: PassiveChatPresentationWindow,
                                         candidate: PassiveChatPresentationWindow, trim: PassiveLazyResidentTailTrim,
                                         mount: Mount) async throws {
        try fixture.publish(current)
        let bottom = try await rehideBottom(fixture, mount: mount, phase: "late-pixel-setup")
        let old = fixture.publication
        let deadlineLowerBound = ContinuousClock.now + .milliseconds(650)
        let ticket = try #require(trim.armIdleRehide(currentWindow: current, candidate: candidate, old: old,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        try #require(trim.mayPublish(id: ticket, old: old, registry: fixture.runtime.registry, ledger: fixture.ledger))
        try fixture.publish(candidate)
        let measured = try await rehideMeasuredClip(fixture, mount: mount, phase: "late-pixel-body")
        let pixel = 1 / measured.sample.scale
        let target = measured.sample.maxOffsetY - pixel
        try #require(target >= 0)
        // The fixture deliberately supplies no input notification: native geometry itself must veto.
        try move(measured.scroll, from: measured.sample.offsetY, to: target)
        let away = try await rehideNativeSample(fixture, mount: mount, rowID: bottom.rowID, phase: "late-pixel-away") {
            !$0.isAtPhysicalBottom && abs($0.maxOffsetY - $0.offsetY - pixel) < 0.001
        }
        try #require(away.lease == bottom.lease && away.maxOffsetY <= bottom.maxOffsetY)
        try #require(ContinuousClock.now < deadlineLowerBound)
        let denied = trim.acknowledgeIdleRehide(id: ticket, new: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        let after = try #require(fixture.ledger.currentLazyViewport(lease: away.lease))
        #expect(ContinuousClock.now < deadlineLowerBound)
        #expect(denied.0 == .rejected && denied.1 == nil)
        #expect(after.sample.offsetY == away.offsetY && !after.sample.isAtPhysicalBottom)
    }

    private func proveForeignRehideVeto(_ fixture: IdleRehideFixture, current: PassiveChatPresentationWindow,
                                        candidate: PassiveChatPresentationWindow, trim: PassiveLazyResidentTailTrim) async throws {
        let other = try IdleRehideFixture(raw: fixture.raw, chat: fixture.baseScope.owner.chatID,
                                          projectRoot: fixture.baseScope.projectRoot)
        let mount = Mount(IdleRehideContent(fixture: other))
        defer { other.runtime.suspend(); mount.close() }
        let native = try await rehideBottom(other, mount: mount, phase: "foreign")
        #expect(native.stamp.owner.windowID != fixture.baseScope.owner.windowID)
        #expect(trim.armIdleRehide(currentWindow: current, candidate: candidate, old: fixture.publication,
            registry: other.runtime.registry, ledger: other.ledger) == nil)
    }

    private func publishVerifiedRehide(_ fixture: IdleRehideFixture, current: PassiveChatPresentationWindow,
                                       candidate: PassiveChatPresentationWindow, trim: PassiveLazyResidentTailTrim,
                                       mount: Mount, detached: IdleRehideDetachedProbe) async throws {
        let old = fixture.publication, owner = fixture.baseScope.owner
        let expectedHidden = Array(old.displayedIDs.prefix(old.displayedIDs.count - candidate.presentedIDs.count))
        let removed = try #require(expectedHidden.last)
        let retained = try #require(candidate.presentedIDs.last)
        let cutoff = ContinuousClock.now
        try detached.seed(fixture, removed: removed, retained: retained, cutoff: cutoff)

        let premature = try #require(trim.armIdleRehide(currentWindow: current, candidate: candidate, old: old,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        let denied = trim.acknowledgeIdleRehide(id: premature, new: old, registry: fixture.runtime.registry,
                                               ledger: fixture.ledger)
        #expect(denied.0 == .rejected && denied.1 == nil)
        detached.expectUnreleased(owner: owner, id: removed)

        let rehideDeadline = ContinuousClock.now + .milliseconds(650)
        let ticket = try #require(trim.armIdleRehide(currentWindow: current, candidate: candidate, old: old,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        try #require(trim.mayPublish(id: ticket, old: old, registry: fixture.runtime.registry, ledger: fixture.ledger))
        try fixture.publish(candidate)
        let last = try #require(fixture.publication.displayedIDs.last)
        _ = try await rehideSettled(fixture, mount: mount, rowID: last, phase: "rehide-body") { $0.rowVisible }
        let accepted = trim.acknowledgeIdleRehide(id: ticket, new: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        try #require(accepted.0 == .confirmed)
        let acknowledgement = try #require(accepted.1)
        let ids = try #require(acknowledgement.exactHiddenIDs(current: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        try #require(ids == expectedHidden)
        #expect(acknowledgement.exactHiddenIDs(current: old, registry: fixture.runtime.registry,
                                               ledger: fixture.ledger) == nil)
        #expect(acknowledgement.exactHiddenIDs(current: fixture.publication, registry: PassiveLazyRowRegistry(),
                                               ledger: PassiveChatRemountLedger()) == nil)
        let confirmed = try #require(fixture.runtime.registry.sample(rowID: last,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        #expect(confirmed.isAtPhysicalBottom)
        let duplicate = trim.acknowledgeIdleRehide(id: ticket, new: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        #expect(duplicate.0 == .rejected && duplicate.1 == nil)

        detached.expectUnreleased(owner: owner, id: removed)
        detached.assertExplicitRelease(owner: owner, ids: ids, removed: removed, retained: retained, cutoff: cutoff)
        let scroll = try #require(scrolls(in: mount.host).first)
        try move(scroll, from: confirmed.offsetY, to: confirmed.maxOffsetY - 1 / confirmed.scale)
        let away = try #require(fixture.ledger.currentLazyViewport(lease: confirmed.lease))
        try #require(!away.sample.isAtPhysicalBottom)
        try move(scroll, from: away.sample.offsetY, to: confirmed.maxOffsetY)
        let returned = try #require(fixture.ledger.currentLazyViewport(lease: confirmed.lease))
        try #require(returned.sample.isAtPhysicalBottom)
        // A deadline expiry must not masquerade as the one-pixel epoch veto.
        let invalidated = acknowledgement.exactHiddenIDs(current: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        try #require(ContinuousClock.now < rehideDeadline)
        #expect(invalidated == nil)
        try await detached.assertReclaimedNativeLifetimes()
    }
}
