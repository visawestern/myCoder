import AppKit
import Combine
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

@MainActor
fileprivate struct ProductionLazyFixtureLeaf: View, Equatable {
    let id: String
    let height: CGFloat
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.height == rhs.height
    }
    var body: some View {
        NativePassiveEagerRevealControllerTests.Marker(id: id).frame(width: 240, height: height)
    }
}

@MainActor @Observable
fileprivate final class ProductionLazyFixture {
    typealias Runtime = PassiveLazyPrependRuntime
    let baseScope: PassiveOrdinaryPrependRuntime.Geometry.Scope
    let capture: PassiveChatDisplayCapture
    let all: [Message]
    var feed: ChatFeedSnapshot
    var publication: Runtime.Publication
    var requestedID: String?
    @ObservationIgnored var sourceRevision: UUID
    @ObservationIgnored let runtime: Runtime
    @ObservationIgnored let ledger: PassiveChatRemountLedger
    @ObservationIgnored var nativeProxyCount = 0
    @ObservationIgnored var explicitProxyCount = 0
    @ObservationIgnored var onLazyViewportWake: (() -> Void)?

    init(projectRoot: String = "synthetic-production-lazy", hydrationVisitID: UUID = UUID()) throws {
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture-production-lazy",
                                                displayGeneration: UUID())
        let scope = PassiveOrdinaryPrependRuntime.Geometry.Scope(owner: owner, projectRoot: projectRoot, hydrationVisitID: hydrationVisitID)
        let capture = PassiveChatDisplayCapture(chatID: owner.chatID, projectRoot: scope.projectRoot)
        let time = Date(timeIntervalSince1970: 42)
        let all: [Message] = (0..<150).flatMap { i in
            [Message(id: "prod-u\(i)", role: .user, content: "Question \(i)", isFinished: true, timestamp: time),
             Message(id: "prod-a\(i)", role: .assistant, content: "Answer \(i)", isFinished: true, timestamp: time)]
        }
        let raw = Array(all.suffix(60)), feed = ChatFeedRenderLogic.snapshot(from: raw)
        let runtime = Runtime(), ledger = PassiveChatRemountLedger(), source = UUID()
        let first = runtime.stageBody(scope: scope, sourceRevision: source, rawIDs: raw.map(\.id),
                                      displayedIDs: feed.messages.map(\.id), ledger: ledger)
        self.publication = try #require(first)
        self.runtime = runtime
        self.ledger = ledger
        self.sourceRevision = source
        self.baseScope = scope
        self.capture = capture
        self.all = all
        self.feed = feed
    }

    var remountScope: PassiveChatRemountLedger.Scope? {
        .init(sceneID: baseScope.owner.windowID, chatID: baseScope.owner.chatID, projectRoot: baseScope.projectRoot)
    }

    func height(_ message: Message) -> CGFloat {
        if message.id == "prod-a124" { return 380 }
        let index = Int(message.id.dropFirst(6)) ?? 0
        return message.role == .user ? 28 : CGFloat(36 + 9 * (index % 5))
    }

    func publish(requestID: UUID, count: Int = 100) throws {
        let source = UUID(), raw = Array(all.suffix(count)), nextFeed = ChatFeedRenderLogic.snapshot(from: raw)
        // Actual production sequence: existing publisher before canonical mutation,
        // completed stock load, then the newly rendered ordinary body.
        runtime.sourceChanged(baseScope: baseScope, previousRevision: sourceRevision, revision: source)
        sourceRevision = source
        runtime.finishPage(requestID: requestID, applied: true)
        let next = runtime.stageBody(scope: baseScope, sourceRevision: source,
            rawIDs: raw.map(\.id), displayedIDs: nextFeed.messages.map(\.id), ledger: ledger)
        publication = try #require(next)
        feed = nextFeed
    }
}

@MainActor
fileprivate struct ProductionLazyContent: View {
    let fixture: ProductionLazyFixture
    @State private var viewportHeight = NativePassiveEagerRevealControllerTests.viewportHeight
    var body: some View {
        let publication = fixture.publication, feed = fixture.feed
        ScrollViewReader { proxy in
            ScrollView {
                PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                    capture: fixture.capture, boundOwner: nil, loadingIndicator: { EmptyView() }, rows: {
                        PassiveChatFeedSurface.makeRows(feed: feed, frameStamp: nil,
                            lazyPrepend: (registry: fixture.runtime.registry, stamp: publication.stamp),
                            confirmedChatID: { fixture.capture.chatID }, separator: { _ in Color.clear.frame(height: 1) },
                            row: { message, _ in ProductionLazyFixtureLeaf(id: message.id, height: fixture.height(message)) })
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    })
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.remountScope,
                                                          onViewportTransition: fixture.onLazyViewportWake)
                        .allowsHitTesting(false).accessibilityHidden(true))
            }
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                onUserScroll: { fixture.runtime.noteInteraction(expectedScope: publication.scope) }))
            .environment(\.passiveTextPoolOwnerID, fixture.baseScope.owner.windowID)
            .onChange(of: fixture.requestedID) { _, id in
                if let id {
                    fixture.explicitProxyCount += 1
                    proxy.scrollTo(id, anchor: .top)
                }
            }
            .onChange(of: publication.stamp) { _, _ in
                fixture.runtime.issueProxy(for: publication, proxy: { id, anchor in
                    fixture.nativeProxyCount += 1
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
                })
            }
        }
    }
}

/// Actual production lazy surface, row markers, runtime, local remount ledger
/// and proxy on a synthetic offscreen native feed. The test supplies only
/// ordinary canonical page data, never a test-controlled recovery scroll.
/// No AppState, real DB, user settings, OS input or active model/action path.
@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Actual ordinary lazy runtime restores a retained user native anchor")
    func lazyProductionUserAnchor() async throws {
        try await exerciseProductionLazy(anchorID: "prod-u123", delta: 8)
    }

    @Test("Actual ordinary lazy runtime restores a retained tall assistant native anchor")
    func lazyProductionAssistantAnchor() async throws {
        try await exerciseProductionLazy(anchorID: "prod-a124", delta: 40)
    }

    private func exerciseProductionLazy(anchorID: String, delta: CGFloat) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try ProductionLazyFixture()
        let mount = Mount(ProductionLazyContent(fixture: fixture))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.onScroll = nil
        bridge.lastUserScrollAt = nil
        defer { fixture.runtime.suspend(); bridge.detach(); mount.close() }
        let old = try await productionLazyReading(fixture, mount: mount, anchorID: anchorID, delta: delta)
        let pixel = 1 / old.backingScale
        let native = try #require(fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try #require(native.rowID == anchorID && abs(native.viewportY - old.rowTopInViewport) < pixel)
        let oldIDs = fixture.feed.messages.map(\.id)
        let requestID = try #require(fixture.runtime.beginPage())
        try #require(fixture.runtime.armWillPrepend(requestID: requestID)) // exact stock-free local admission only
        try #require(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil)
        try fixture.publish(requestID: requestID)
        let actualIDs = fixture.feed.messages.map(\.id)
        #expect(actualIDs.count == 100 && Set(actualIDs).count == 100 && Array(actualIDs.suffix(60)) == oldIDs)
        // Measure every explicit display boundary, not only a final success.
        // The actual runtime itself is the only recovery authority here.
        let deadline = ContinuousClock.now + .milliseconds(650)
        var displayed = 0, missed = 0
        var maxError: CGFloat = 0
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            displayed += 1
            if let y = productionLazyVisibleY(mount, rowID: anchorID) { maxError = max(maxError, abs(y - old.rowTopInViewport)) }
            else { missed += 1 }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        print("P01 production_lazy target=\(anchorID) displays=\(displayed) missed=\(missed) maxError=\(maxError) pixel=\(pixel)")
        let final = try await settled(mount, rowID: anchorID) {
            $0.rowVisible && abs($0.rowTopInViewport - old.rowTopInViewport) < pixel
        }
        #expect(abs(final.rowTopInViewport - old.rowTopInViewport) < pixel)
        #expect(fixture.nativeProxyCount == 1 && !fixture.runtime.hasPendingPage)
        #expect(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil)
        #expect(final.maxOffsetY - final.offsetY >= pixel)
        // These sample counters are deliberately observations; a nonzero
        // value prevents a separate no-flicker claim, even if recovery passes.
    }

    @Test("Actual lazy production reservation cancels on one real physical pixel before canonical publication")
    func lazyProductionInputVeto() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try ProductionLazyFixture()
        let mount = Mount(ProductionLazyContent(fixture: fixture))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.onScroll = nil
        bridge.lastUserScrollAt = nil
        defer { fixture.runtime.suspend(); bridge.detach(); mount.close() }
        let before = try await productionLazyReading(fixture, mount: mount, anchorID: "prod-a124", delta: 40)
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / before.backingScale
        let requestID = try #require(fixture.runtime.beginPage())
        try #require(fixture.runtime.armWillPrepend(requestID: requestID))
        let currentScope = fixture.publication.scope
        let stale = PassiveOrdinaryPrependRuntime.Geometry.Scope(owner: currentScope.owner,
            projectRoot: currentScope.projectRoot, hydrationVisitID: UUID())
        fixture.runtime.noteInteraction(expectedScope: stale)
        #expect(fixture.runtime.hasPendingPage)
        try move(scroll, from: before.offsetY, to: before.offsetY - pixel)
        let moved = try await settled(mount, rowID: "prod-a124") { abs($0.offsetY - before.offsetY + pixel) < pixel / 2 }
        #expect(abs(moved.offsetY - before.offsetY) >= pixel - 0.01)
        fixture.runtime.noteInteraction(expectedScope: currentScope)
        #expect(!fixture.runtime.hasPendingPage)
        try fixture.publish(requestID: requestID)
        let deadline = ContinuousClock.now + .milliseconds(650)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        #expect(fixture.feed.count == 100 && fixture.nativeProxyCount == 0 && !fixture.runtime.hasPendingPage)
        #expect(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil)
    }

    @Test("Direct lazy page revokes old anchor before its exact will-prepend hook without falling through to stock",
          arguments: [false, true])
    func lazyProductionPreArmInputVeto(notify: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try ProductionLazyFixture()
        let mount = Mount(ProductionLazyContent(fixture: fixture))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.onScroll = nil
        bridge.lastUserScrollAt = nil
        defer { fixture.runtime.suspend(); bridge.detach(); mount.close() }
        let before = try await productionLazyReading(fixture, mount: mount, anchorID: "prod-a124", delta: 40)
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / before.backingScale
        let requestID = try #require(fixture.runtime.beginPage())
        try move(scroll, from: before.offsetY, to: before.offsetY - pixel)
        let moved = try await settled(mount, rowID: "prod-a124") { abs($0.offsetY - before.offsetY + pixel) < pixel / 2 }
        #expect(abs(moved.offsetY - before.offsetY) >= pixel - 0.01)
        if notify { fixture.runtime.noteInteraction(expectedScope: fixture.publication.scope) }
        // The actual direct callback is tied to this invocation UUID. Any
        // foreign callback cannot consume the revoked or live reservation.
        let foreignHandled = fixture.runtime.armWillPrepend(requestID: UUID())
        #expect(!foreignHandled)
        let exactHandled = fixture.runtime.armWillPrepend(requestID: requestID)
        try #require(exactHandled, "Known revoked direct page must not fall through to stale legacy compensation")
        #expect(!fixture.runtime.hasPendingPage)
        try fixture.publish(requestID: requestID)
        let deadline = ContinuousClock.now + .milliseconds(650)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        #expect(fixture.feed.count == 100 && fixture.nativeProxyCount == 0 && !fixture.runtime.hasPendingPage)
        #expect(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil)
    }

    @Test("Exact local one-shot lazy native trim acknowledges verified resident latest-ten without changing stock raw sixty")
    func lazyProductionResidentTenNativeAcknowledgement() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lazy-resident-ten-" + UUID().uuidString)
        try #require(!FileManager.default.fileExists(atPath: root.path))
        let fixture = try ProductionLazyFixture(projectRoot: root.path)
        let session = fixture.baseScope.owner.chatID
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        let generation = try #require(database.startupReadReceipt)
        let dbBridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        try database.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try database.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        for item in fixture.all {
            let body = item.id == "prod-a145" ? "Synthetic error response retained with its question" : item.content
            try database.insertMessage(id: item.id, sessionId: session, role: item.role == .user ? "user" : "assistant",
                                       content: body, isFinished: item.id != "prod-a149")
        }
        let total = dbBridge.messageCount(sessionId: session)
        try #require(total == 300 && !ChatScrollLogic.usesEagerFeedStack(totalMessageCount: total))
        let raw = dbBridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        let rawIDs = raw.map(\.id), canonical = ChatFeedRenderLogic.snapshot(from: raw)
        try #require(rawIDs.count == 60 && rawIDs == Array(fixture.all.suffix(60)).map(\.id))
        try #require(canonical.messages.map(\.id) == rawIDs)
        let source = fixture.sourceRevision
        let initialPublication = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: canonical.messages.map(\.id), ledger: fixture.ledger)
        fixture.publication = try #require(initialPublication)
        fixture.feed = canonical
        let mount = Mount(ProductionLazyContent(fixture: fixture))
        let scrollBridge = ChatScrollBridge.shared
        scrollBridge.detach()
        defer { fixture.runtime.suspend(); scrollBridge.detach(); mount.close() }
        let last = try #require(fixture.publication.displayedIDs.last)
        let first = try await settled(mount, rowID: last) { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / first.backingScale
        // Prove the real old native bottom, not invented first-opening
        // permission. This is a post-bottom resident component scenario.
        try move(scroll, from: first.offsetY, to: first.maxOffsetY)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        let oldNative = try #require(fixture.runtime.registry.sample(rowID: last, stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try #require(oldNative.isAtPhysicalBottom)

        let requested = try #require(PassiveStructuralSpanReceipt.capture(raw: raw, displayed: canonical,
            owner: fixture.baseScope.owner, projectRoot: root.path, revision: source, protectedIDs: []))
        let spanValue = try database.readLocalDisplayHistorySpan(sessionID: session,
            userAnchorCount: raw.lazy.filter { $0.role == .user }.count)
        let span = try #require(spanValue)
        let receipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(span: span, requested: requested, current: requested))
        let evidence = try #require(PassiveChatPresentationWindow.Evidence.validated(receipt: receipt, canonical: canonical,
            owner: fixture.baseScope.owner, projectRoot: root.path, sourceRevision: source,
            protectedDisplayIDs: [], confirmedBottom: oldNative.isAtPhysicalBottom, searchingOrSeeking: false))
        let window = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
        try #require(window.hasHiddenCanonicalRows && window.hiddenPrefixCount == 40)
        let projection = window.presentation(canonical: canonical, owner: fixture.baseScope.owner)
        let presented = projection.messages.map(\.id)
        #expect(presented == Array(rawIDs.suffix(20)))
        #expect(projection.messages.filter { $0.role == .user }.map(\.id) == (140..<150).map { "prod-u\($0)" })
        #expect(projection.messages.contains { $0.id == "prod-a145" && $0.content.hasPrefix("Synthetic error response") })
        #expect(projection.messages.contains { $0.id == "prod-a149" && !$0.isFinished })
        // A genuine physical pixel between reservation and first body must revoke it.
        let trim = PassiveLazyResidentTailTrim()
        let veto = try #require(trim.arm(window: window, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        try move(scroll, from: oldNative.offsetY, to: oldNative.maxOffsetY - pixel)
        let mayPublishVeto = trim.mayPublish(id: veto, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        #expect(!mayPublishVeto)
        #expect(fixture.publication.displayedIDs == rawIDs)
        let awayOld = try await settled(mount, rowID: last) { $0.rowVisible && $0.maxOffsetY - $0.offsetY >= pixel }
        try move(scroll, from: awayOld.offsetY, to: awayOld.maxOffsetY)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        // An explicit interaction/seek cancellation is terminal for the same ID.
        let canceled = try #require(trim.arm(window: window, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        trim.cancel(id: canceled)
        let canceledMayPublish = trim.mayPublish(id: canceled, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        #expect(!canceledMayPublish)
        // Actual current topmost retained row must cover the viewport start:
        // an unregistered older row cannot be inferred absent from a gap.
        let top = try #require(fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try #require(top.viewportY <= 0 && top.viewportY + top.rowHeight > 0)
        let permit = try #require(trim.arm(window: window, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        let mayPublish = trim.mayPublish(id: permit, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        try #require(mayPublish)
        // Only the passive presentation changes. No raw message/source
        // publisher, stock page hook, model context or navigator operation.
        let projected = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: presented, ledger: fixture.ledger, structuralWindow: window)
        fixture.publication = try #require(projected)
        fixture.feed = projection
        try #require(fixture.publication.rawIDs == rawIDs && fixture.publication.stamp.sourceRevision == source)
        try #require(fixture.publication.displayedIDs == presented)
        // Await only actual marker realization; the component, not the test,
        // owns its one exact local physical correction to the new max.
        let projectedGeometry = try await settled(mount, rowID: last) { $0.rowVisible }
        let outcome = trim.acknowledge(id: permit, new: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        try #require(outcome == .confirmed)
        let after = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        let replay = trim.acknowledge(id: permit, new: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        #expect(replay == .rejected)
        print("P01 resident trim local before gap=\(projectedGeometry.maxOffsetY - projectedGeometry.offsetY) after gap=\(after.maxOffsetY - after.offsetY)")
        let acknowledgement = try #require(fixture.runtime.registry.sample(rowID: last,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        #expect(acknowledgement.isAtPhysicalBottom)
        #expect(fixture.nativeProxyCount == 0 && !fixture.runtime.hasPendingPage)
        #expect(scrollBridge.prependAnchor == nil && scrollBridge.prependRowAnchor == nil)
        // One physical upward pixel rejects the same last-row bottom receipt.
        try move(scroll, from: after.offsetY, to: after.maxOffsetY - pixel)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && $0.maxOffsetY - $0.offsetY >= pixel }
        let away = try #require(fixture.runtime.registry.sample(rowID: last,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        #expect(!away.isAtPhysicalBottom && away.lease == acknowledgement.lease && away.mapping == acknowledgement.mapping)
        // User requests an older *resident* turn. Render it without changing the
        // SQL/raw source or invoking the ordinary page hook.
        let anchorID = "prod-u141"
        fixture.requestedID = anchorID
        let aligned = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport) < pixel }
        try move(scroll, from: aligned.offsetY, to: aligned.offsetY + 8)
        let reading = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport + 8) < pixel }
        let beforeReveal = try #require(fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try #require(beforeReveal.rowID == anchorID && !beforeReveal.isAtPhysicalBottom)
        let vetoed = try #require(fixture.runtime.beginResidentReveal(window: window) { _, _ in })
        try move(scroll, from: reading.offsetY, to: reading.offsetY + pixel)
        let mayRevealAfterInput = fixture.runtime.mayPublishResidentReveal(vetoed)
        #expect(!mayRevealAfterInput && fixture.publication.displayedIDs == presented)
        let moved = try await settled(mount, rowID: anchorID) { abs($0.offsetY - reading.offsetY - pixel) < 0.01 }
        try move(scroll, from: moved.offsetY, to: reading.offsetY)
        let restored = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport - reading.rowTopInViewport) < pixel }
        var completion: (UUID, Bool)?
        let reveal = try #require(fixture.runtime.beginResidentReveal(window: window) { id, accepted in completion = (id, accepted) })
        let revealed = reveal.window.presentation(canonical: canonical, owner: fixture.baseScope.owner)
        let revealedIDs = revealed.messages.map(\.id)
        #expect(revealedIDs == Array(rawIDs.suffix(22)) && reveal.window.hiddenPrefixCount == 38)
        let mayReveal = fixture.runtime.mayPublishResidentReveal(reveal)
        try #require(mayReveal)
        let revealedBody = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: revealedIDs, ledger: fixture.ledger, structuralWindow: reveal.window)
        fixture.publication = try #require(revealedBody)
        fixture.feed = revealed
        let final = try await settled(mount, rowID: anchorID) {
            $0.rowVisible && abs($0.rowTopInViewport - restored.rowTopInViewport) < pixel && $0.maxOffsetY - $0.offsetY >= pixel
        }
        let deadline = ContinuousClock.now + .milliseconds(650)
        while completion == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(8)) }
        #expect(completion?.0 == reveal.requestID && completion?.1 == true)
        #expect(fixture.nativeProxyCount == 1 && !fixture.runtime.hasPendingPage)
        #expect(fixture.publication.rawIDs == rawIDs && fixture.publication.stamp.sourceRevision == source)
        #expect(scrollBridge.prependAnchor == nil && scrollBridge.prependRowAnchor == nil)
        print("P01 resident reveal native before=\(restored.rowTopInViewport) after=\(final.rowTopInViewport) raw=\(rawIDs.count) shown=\(revealedIDs.count)")
        // A second isolated resident presentation checks input arriving AFTER
        // issuing the shorter body but BEFORE its local bottom acknowledgement.
        // Return to full canonical first; there is no ordinary page/source event.
        let full = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: rawIDs, ledger: fixture.ledger)
        fixture.publication = try #require(full)
        fixture.feed = canonical
        fixture.requestedID = last
        let fullVisible = try await settled(mount, rowID: last) { $0.rowVisible }
        try move(scroll, from: fullVisible.offsetY, to: fullVisible.maxOffsetY)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        let postBodyInputTicket = try #require(trim.arm(window: window, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger))
        let postBodyMayPublish = trim.mayPublish(id: postBodyInputTicket, old: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        try #require(postBodyMayPublish)
        let postBodyProjection = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: presented, ledger: fixture.ledger, structuralWindow: window)
        fixture.publication = try #require(postBodyProjection)
        fixture.feed = projection
        let beforeInput = try await settled(mount, rowID: last) { $0.rowVisible }
        // The actual UI's exact local event calls cancellation before delivery.
        // Synthetic component does not inject OS events; invoke that cancellation then physically move its own clip.
        trim.cancel(id: postBodyInputTicket)
        try move(scroll, from: beforeInput.offsetY, to: beforeInput.offsetY - pixel)
        let inputPosition = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.offsetY - beforeInput.offsetY + pixel) < 0.01 }
        let postBodyOutcome = trim.acknowledge(id: postBodyInputTicket, new: fixture.publication,
            registry: fixture.runtime.registry, ledger: fixture.ledger)
        #expect(postBodyOutcome == .rejected)
        let afterVeto = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.offsetY - inputPosition.offsetY) < 0.01 }
        #expect(afterVeto.maxOffsetY - afterVeto.offsetY >= pixel)
        let stored = try database.getMessagesBySession(sessionId: session)
        let reread = dbBridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        #expect(stored.map(\.id) == fixture.all.map(\.id))
        #expect(reread.map(\.id) == rawIDs && reread.map(\.content) == raw.map(\.content))
        #expect(database.startupReadReceipt == generation)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        print("P01 lazy_resident_ten raw=\(rawIDs.count) displayed=\(presented.count) exactBottom=\(acknowledgement.isAtPhysicalBottom) onePixelVeto=\(!away.isAtPhysicalBottom)")
    }

    @Test("Actual settled SQLite lazy source keeps navigator-only publication and revokes on generic source changes")
    func lazyResidentCoordinatorSameReadAndPostSettle() async throws {
        try await exerciseLazyResidentCoordinator(visibleWindow: false)
    }

    @Test("Opt-in actual visible lazy window proves the source-bound idle deadline with injected time",
          .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_POSITIVE_LAZY_IDLE_WINDOW"] == "1"))
    func nativePositiveLazyIdleDeadline() async throws {
        try await exerciseLazyResidentCoordinator(visibleWindow: true)
    }

    private func exerciseLazyResidentCoordinator(visibleWindow: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("p01-coordinator-\(UUID())")
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = "fixture-production-lazy"
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic stream write") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
                                 initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false))
        store.currentSessionID = session
        let fixture = try ProductionLazyFixture(projectRoot: root.path, hydrationVisitID: store.partsHydrationVisitID)
        // Real navigator deliberately omits empty user previews. Give only
        // unloaded older users inert text, retaining an empty-prose resident60
        // so the real store cannot enter markdown/theme prewarming in this fixture.
        let olderUserIDs = fixture.all.prefix(240).filter { $0.role == .user }.map(\.id)
        let olderUsers = Set(olderUserIDs)
        try #require(olderUserIDs.count == 120)
        for item in fixture.all {
            let content = olderUsers.contains(item.id) ? "Synthetic older user \(item.id)" : ""
            try db.insertMessage(id: item.id, sessionId: session, role: item.role == .user ? "user" : "assistant",
                                 content: content, reasoning: item.role == .assistant ? "Synthetic \(item.id)" : nil, isFinished: true)
        }
        let coordinator = PassiveLazyStructuralPanelRuntime()
        var actualIdleSignals = 0
        let positiveSource = PassiveVisualHistorySource(sceneID: fixture.baseScope.owner.windowID, bridge: bridge)
        var identity: PassiveLazyIdleEncounterTracker.SourceIdentity?
        fixture.onLazyViewportWake = { [weak coordinator, weak native = fixture.runtime, weak ledger = fixture.ledger] in
            guard let coordinator, let native, let ledger else { return }
            actualIdleSignals += 1
            coordinator.observeIdleViewport(native: native, ledger: ledger,
                source: identity == nil ? nil : positiveSource, sourceIdentity: identity)
        }
        var source = UUID(), sourceEvents = 0, metadataEvents = 0
        // Exact production source rule: every generic publisher revokes the
        // passive candidate, even when IDs and content happen to be unchanged.
        let subscription = store.objectWillChange.sink { _ in
            MainActor.assumeIsolated {
                source = UUID()
                sourceEvents += 1
                coordinator.discard(native: fixture.runtime)
            }
        }
        let metadataSubscription = store.openingNavigatorMetadataChanges.sink { publication in
            MainActor.assumeIsolated {
                #expect(store.isCurrentOpeningNavigatorMetadata(publication))
                metadataEvents += 1
            }
        }
        defer {
            subscription.cancel()
            metadataSubscription.cancel()
            coordinator.discard(native: fixture.runtime)
            fixture.runtime.suspend()
        }
        // Ordinary opening and its actual independently completed navigator;
        // no suppression of generic canonical source changes.
        store.loadFromDatabase(sessionId: session, limit: ChatWindowLogic.initialTail, deferNavigator: true)
        try #require(fixture.baseScope.hydrationVisitID == store.partsHydrationVisitID)
        let raw = store.messages, rawIDs = raw.map(\.id), canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let canonicalIDs = canonical.messages.map(\.id)
        let generation = try #require(db.startupReadReceipt)
        try #require(raw.count == 60 && canonical.count == 60 && bridge.messageCount(sessionId: session) == 300 && !store.visibleUsesEagerFeedStack)
        let originalRevision = source
        let original = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: originalRevision,
            rawIDs: rawIDs, displayedIDs: canonicalIDs, ledger: fixture.ledger)
        fixture.publication = try #require(original)
        fixture.feed = canonical
        try #require(coordinator.recordPublication(fixture.publication))
        let beforeNavigatorEvents = sourceEvents
        let mount = Mount(ProductionLazyContent(fixture: fixture), visibleOnScreen: visibleWindow)
        let scrollBridge = ChatScrollBridge.shared
        scrollBridge.detach()
        defer { scrollBridge.detach(); mount.close() }
        // Actual index-only completion must keep the exact recorded body and
        // source. Generic canonical/DB-change events are still tested below.
        let navigatorDeadline = ContinuousClock.now + .seconds(5)
        while !store.passiveLocalNavigatorReady && ContinuousClock.now < navigatorDeadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(store.passiveLocalNavigatorReady && sourceEvents == beforeNavigatorEvents && metadataEvents == 1)
        try #require(store.presentedNavigatorIndex.map(\.id) == olderUserIDs)
        try #require(store.presentedNavigatorIndex.map(\.ordinal) == Array(1...120))
        try #require(source == originalRevision && !coordinator.hasState && coordinator.window == nil && coordinator.desired == original)
        #expect(store.messages.map(\.id) == rawIDs)
        #expect(store.messages.map(\.content) == raw.map(\.content))
        #expect(store.messages.map(\.role) == raw.map(\.role))
        #expect(store.messages.map(\.reasoning) == raw.map(\.reasoning))
        // The same current native body remains valid. The actual post-settle
        // path still obtains its own independent typed SQL span.
        let settledSource = source
        if visibleWindow {
            let scope = PassiveVisualHistoryScope(owner: fixture.baseScope.owner, projectRoot: root.path,
                sessionDirectory: root.path, hydrationVisitID: fixture.baseScope.hydrationVisitID,
                sourceRevision: settledSource)
            identity = .init(scope: scope,
                backendScope: .init(projectID: "fixture", projectPath: root.path, chatID: session, chatDirectory: root.path),
                backendVisit: .init(projectOwnershipEpoch: UUID(), chatOwnershipEpoch: 1),
                sourceObjectID: ObjectIdentifier(positiveSource))
        }
        let current = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: settledSource,
            rawIDs: rawIDs, displayedIDs: canonicalIDs, ledger: fixture.ledger)
        fixture.publication = try #require(current)
        #expect(fixture.publication == original)
        try #require(coordinator.recordPublication(fixture.publication))
        let last = try #require(canonicalIDs.last)
        let first = try await settled(mount, rowID: last) { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / first.backingScale
        try move(scroll, from: first.offsetY, to: first.maxOffsetY)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        let lastNative = try #require(fixture.runtime.registry.sample(rowID: last, stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try #require(lastNative.isAtPhysicalBottom && source == settledSource)
        // Exact input authority exists even before a read/candidate. Use the
        // actual fixture window and current owner; no OS event is synthesized.
        let inputScope = PassiveStructuralPanelRuntime.Scope(owner: fixture.baseScope.owner,
            projectRoot: root.path, hydrationVisitID: store.partsHydrationVisitID)
        let inputOwner = PassiveStructuralPanelRuntime()
        inputOwner.enter(inputScope)
        let localInput = coordinator.localInputScroll(currentScope: inputOwner.scope, currentChatID: store.currentSessionID,
            currentRoot: root.path, currentVisit: store.partsHydrationVisitID, ledger: fixture.ledger, eventWindow: mount.window)
        try #require(localInput === scroll && !coordinator.hasState && !coordinator.hasPendingRead)
        let staleScope = PassiveStructuralPanelRuntime.Scope(owner: fixture.baseScope.owner,
            projectRoot: root.path, hydrationVisitID: UUID())
        #expect(coordinator.localInputScroll(currentScope: staleScope, currentChatID: store.currentSessionID,
            currentRoot: root.path, currentVisit: store.partsHydrationVisitID, ledger: fixture.ledger, eventWindow: mount.window) == nil)
        #expect(coordinator.localInputScroll(currentScope: inputOwner.scope, currentChatID: store.currentSessionID,
            currentRoot: root.path, currentVisit: store.partsHydrationVisitID, ledger: fixture.ledger, eventWindow: nil) == nil)
        // The actual call site marks this existing passive owner interacted
        // before event delivery. Isolate that veto from the positive no-input fixture.
        inputOwner.noteInteraction()
        #expect(inputOwner.interacted)
        let captured = try #require(PassiveStructuralSpanReceipt.capture(raw: store.messages, displayed: canonical,
            owner: fixture.baseScope.owner, projectRoot: root.path, revision: settledSource, protectedIDs: []))
        let spanValue = try db.readBoundedLocalDisplayTail(sessionID: session, expectedGeneration: generation)
        let span = try #require(spanValue)
        let currentReceipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(span: span, requested: captured, current: captured))
        let settledEvidence = try #require(PassiveChatPresentationWindow.Evidence.validated(receipt: currentReceipt,
            canonical: canonical, owner: fixture.baseScope.owner, projectRoot: root.path, sourceRevision: settledSource,
            protectedDisplayIDs: [], confirmedBottom: lastNative.isAtPhysicalBottom, searchingOrSeeking: false))
        let nextWindow = PassiveChatPresentationWindow(canonical: canonical, evidence: settledEvidence)
        let installedSettled = coordinator.installCandidate(window: nextWindow, sourceRevision: settledSource,
            scope: fixture.baseScope, rawIDs: rawIDs, hiddenRawIDs: currentReceipt.hiddenRawIDs, bridge: bridge, generation: generation)
        try #require(installedSettled)
        let trimID = try #require(coordinator.beginTrim(native: fixture.runtime, ledger: fixture.ledger))
        #expect(coordinator.trimID == trimID && coordinator.window?.presentedIDs.count == 20)
        let trimPrepared = coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger)
        try #require(trimPrepared)
        let shortened = try #require(coordinator.window)
        let projected = shortened.presentation(canonical: canonical, owner: fixture.baseScope.owner)
        let projectedPub = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: settledSource,
            rawIDs: rawIDs, displayedIDs: projected.messages.map(\.id), ledger: fixture.ledger, structuralWindow: shortened)
        fixture.publication = try #require(projectedPub)
        fixture.feed = projected
        try #require(coordinator.recordPublication(fixture.publication))
        _ = try await settled(mount, rowID: last) { $0.rowVisible }
        try #require(coordinator.acknowledgeTrim(publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger) == .confirmed)
        #expect(coordinator.acknowledged == fixture.publication && coordinator.hasHiddenRows && !coordinator.isTransitionPending)
        // Real reader position before/after a vetoed unissued reveal: old
        // acknowledged suffix must stay, not jump to full canonical on input.
        let anchorID = "prod-u141"
        fixture.requestedID = anchorID
        let aligned = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport) < pixel }
        try move(scroll, from: aligned.offsetY, to: aligned.offsetY + 8)
        let old = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport + 8) < pixel }
        let vetoed = coordinator.beginReveal(native: fixture.runtime, onCompletion: { _, _ in })
        try #require(vetoed)
        try move(scroll, from: old.offsetY, to: old.offsetY + pixel)
        let canPublishMoved = coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger)
        #expect(!canPublishMoved)
        let retained = coordinator.cancelUnissuedReveal(native: fixture.runtime)
        #expect(retained && coordinator.window?.revision == shortened.revision && coordinator.hasHiddenRows)
        #expect(coordinator.acknowledged == fixture.publication && fixture.feed.count == 20)
        let moved = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.offsetY - old.offsetY - pixel) < 0.01 }
        try move(scroll, from: moved.offsetY, to: old.offsetY)
        _ = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport - old.rowTopInViewport) < pixel }
        var completedReveal = false
        let reverse = coordinator.beginReveal(native: fixture.runtime, onCompletion: { id, accepted in
            completedReveal = coordinator.finishReveal(id: id, accepted: accepted)
        })
        try #require(reverse)
        let reversePrepared = coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger)
        try #require(reversePrepared)
        let expanded = try #require(coordinator.window)
        let expandedFeed = expanded.presentation(canonical: canonical, owner: fixture.baseScope.owner)
        let expandedPub = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: settledSource,
            rawIDs: rawIDs, displayedIDs: expandedFeed.messages.map(\.id), ledger: fixture.ledger, structuralWindow: expanded)
        fixture.publication = try #require(expandedPub)
        fixture.feed = expandedFeed
        try #require(coordinator.recordPublication(fixture.publication))
        let final = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport - old.rowTopInViewport) < pixel }
        let revealDeadline = ContinuousClock.now + .milliseconds(650)
        while !completedReveal && ContinuousClock.now < revealDeadline { try await Task.sleep(for: .milliseconds(8)) }
        #expect(completedReveal && coordinator.acknowledged == fixture.publication && !coordinator.isTransitionPending)
        #expect(expandedFeed.count == 22 && fixture.nativeProxyCount == 1 && source == settledSource)
        #expect(store.messages.map(\.id) == rawIDs && bridge.messageCount(sessionId: session) == 300)
        if visibleWindow {
            try await provePositiveIdleDeadline(fixture, coordinator: coordinator, source: positiveSource,
                                                mount: mount, sourceRevision: settledSource, expanded: expanded)
        } else {
            // Actual production-lazy native callback now reaches the same
            // coordinator that owns this real acknowledged partially revealed
            // suffix. This automatic fixture is offscreen; it must never create
            // a positive idle encounter or a release/timer claim.
            try #require(coordinator.hasRevealedIdleRows)
            let signalsBeforeInput = actualIdleSignals
            let nativeBeforeInput = try #require(fixture.runtime.registry.visibleAnchor(
                stamp: fixture.publication.stamp, ledger: fixture.ledger))
            try move(scroll, from: nativeBeforeInput.offsetY, to: nativeBeforeInput.offsetY + pixel)
            let idleSignalDeadline = ContinuousClock.now + .seconds(2)
            while actualIdleSignals <= signalsBeforeInput && ContinuousClock.now < idleSignalDeadline {
                try await Task.sleep(for: .milliseconds(8))
            }
            #expect(actualIdleSignals > signalsBeforeInput)
            #expect(coordinator.idleObservation.current == nil)
            let idleSource = PassiveVisualHistorySource(sceneID: fixture.baseScope.owner.windowID, bridge: bridge)
            let idleScope = PassiveVisualHistoryScope(owner: fixture.baseScope.owner, projectRoot: root.path,
                sessionDirectory: root.path, hydrationVisitID: fixture.baseScope.hydrationVisitID, sourceRevision: settledSource)
            #expect(coordinator.idleDeadline.prepare(observation: coordinator.idleObservation.current,
                source: idleSource, scope: idleScope) == nil)
            #expect(coordinator.idleDeadline.request == nil && coordinator.idleDeadline.armed == nil)
            let idleInput = coordinator.idleObservation.interactionID
            coordinator.noteIdleInput()
            #expect(coordinator.idleObservation.interactionID != idleInput && coordinator.idleObservation.current == nil)
        }
        // Update one older *unloaded synthetic* user preview, then the actual
        // existing navigator refresh emits its generic publisher. Raw resident
        // content and IDs stay unchanged; the acknowledged window must revoke.
        try db.insertMessage(id: "prod-u0", sessionId: session, role: "user", content: "Synthetic navigator preview changed")
        let beforeRefresh = sourceEvents
        store.refreshNavigatorIndex(sessionId: session)
        #expect(sourceEvents > beforeRefresh && source != settledSource && metadataEvents == 1)
        #expect(!coordinator.hasState && coordinator.window == nil && coordinator.desired == nil)
        #expect(!coordinator.hasRevealedIdleRows && coordinator.idleObservation.current == nil)
        #expect(coordinator.idleDeadline.request == nil && coordinator.idleDeadline.armed == nil)
        #expect(store.messages.map(\.id) == rawIDs && store.messages.map(\.content) == raw.map(\.content))
        #expect(store.messages.map(\.role) == raw.map(\.role))
        #expect(store.messages.map(\.reasoning) == raw.map(\.reasoning))
        #expect(bridge.messageCount(sessionId: session) == 300)
        #expect(db.startupReadReceipt == generation && !FileManager.default.fileExists(atPath: root.path))
        print("P01 coordinator actual sourceEvents=\(sourceEvents - beforeNavigatorEvents) refreshRevoked=\(!coordinator.hasState) raw=\(rawIDs.count) shown=\(expandedFeed.count) anchor=\(old.rowTopInViewport)→\(final.rowTopInViewport)")
    }

    /// Opt-in only: this test is allowed to display the synthetic non-key
    /// window. Actual registry visibility is mandatory; time alone is injected.
    private func provePositiveIdleDeadline(
        _ fixture: ProductionLazyFixture, coordinator: PassiveLazyStructuralPanelRuntime,
        source: PassiveVisualHistorySource, mount: Mount, sourceRevision: UUID, expanded: PassiveChatPresentationWindow
    ) async throws {
        let earlier = try #require(expanded.presentedIDs.first)
        let stamp = fixture.publication.stamp
        let lease = try #require(fixture.ledger.activeLease)
        let from = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        let scroll = try #require(fixture.ledger.currentLazyNativeScroll(lease: lease))
        coordinator.noteIdleInput()
        try move(scroll, from: from.sample.offsetY, to: 0)
        _ = try await settled(mount, rowID: earlier) { $0.rowVisible }
        let seen = try await waitPositiveIdleObservation(fixture, coordinator: coordinator, mount: mount) {
            $0.observedGroups.contains(earlier) && !$0.viewport.isAtPhysicalBottom
        }
        #expect(seen.encounteredGroups.contains(earlier))
        #expect(seen.viewport.observedVisibleIDs.contains(Data(earlier.utf8)))
        coordinator.noteIdleInput()
        let viewed = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        try move(scroll, from: viewed.sample.offsetY, to: viewed.sample.maxOffsetY)
        // LazyVStack replaces estimates as the tail becomes visible. First let
        // that real row settle, then finish the user's downward gesture against
        // the measured height. No movement is permitted once the timer arms.
        let lastID = try #require(expanded.presentedIDs.last)
        _ = try await settled(mount, rowID: lastID) { $0.rowVisible }
        let measured = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        if !measured.sample.isAtPhysicalBottom {
            coordinator.noteIdleInput()
            try move(scroll, from: measured.sample.offsetY, to: measured.sample.maxOffsetY)
        }
        let bottom = try await waitPositiveIdleObservation(fixture, coordinator: coordinator, mount: mount) {
            $0.mayCheckDeadline
        }
        #expect(bottom.viewport.stamp == stamp && bottom.viewport.lease == lease)
        #expect(bottom.encounteredGroups.contains(earlier) && bottom.viewport.isAtPhysicalBottom)
        let scope = PassiveVisualHistoryScope(owner: fixture.baseScope.owner, projectRoot: fixture.baseScope.projectRoot,
            sessionDirectory: fixture.baseScope.projectRoot, hydrationVisitID: fixture.baseScope.hydrationVisitID,
            sourceRevision: sourceRevision)
        let state = coordinator.idleDeadline
        let request = try #require(state.prepare(observation: bottom, source: source, scope: scope))
        let opening = try #require(try source.open(scope: scope))
        let start = ContinuousClock.now
        let ticket = try #require(state.arm(request, opening: opening, current: bottom, now: start))
        #expect(ticket.due == start + .seconds(300))
        fixture.onLazyViewportWake?()
        let at299 = try #require(coordinator.idleObservation.current)
        #expect(state.verify(wakeID: ticket.id, current: at299, source: source, scope: scope,
            now: start + .seconds(299)) == nil)
        // Actual physical away/return before the due instant changes the
        // local epoch even if the deferred observer coalesces it into one
        // signal. The already armed ticket must not authorize at 300.
        let beforeMove = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        let pixel = 1 / beforeMove.sample.scale
        try move(scroll, from: beforeMove.sample.offsetY, to: beforeMove.sample.maxOffsetY - pixel)
        let away = try #require(fixture.ledger.currentLazyViewport(lease: lease))
        try #require(!away.sample.isAtPhysicalBottom)
        try move(scroll, from: away.sample.offsetY, to: beforeMove.sample.maxOffsetY)
        let returned = try await waitPositiveIdleObservation(fixture, coordinator: coordinator, mount: mount) {
            $0.mayCheckDeadline && $0.viewport.viewportEpoch != bottom.viewport.viewportEpoch
        }
        #expect(state.armed == nil && state.verify(wakeID: ticket.id, current: returned, source: source, scope: scope,
            now: start + .seconds(300)) == nil)
        try verifyFreshPositiveDeadline(fixture, coordinator: coordinator, source: source, scope: scope,
                                        observation: returned, earlier: earlier, now: start + .seconds(299))
        coordinator.noteIdleInput()
        #expect(state.armed == nil && state.verified == nil && coordinator.idleObservation.current == nil)
    }

    private func verifyFreshPositiveDeadline(_ fixture: ProductionLazyFixture,
                                             coordinator: PassiveLazyStructuralPanelRuntime,
                                             source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope,
                                             observation: PassiveLazyIdleEncounterTracker.Observation,
                                             earlier: String, now: ContinuousClock.Instant) throws {
        let state = coordinator.idleDeadline
        let request = try #require(state.prepare(observation: observation, source: source, scope: scope))
        let opening = try #require(try source.open(scope: scope))
        let ticket = try #require(state.arm(request, opening: opening, current: observation, now: now))
        #expect(ticket.due == now + .seconds(300))
        fixture.onLazyViewportWake?()
        let before = try #require(coordinator.idleObservation.current)
        #expect(state.verify(wakeID: ticket.id, current: before, source: source, scope: scope,
            now: now + .seconds(299)) == nil)
        fixture.onLazyViewportWake?()
        let atDue = try #require(coordinator.idleObservation.current)
        let verified = try #require(state.verify(wakeID: ticket.id, current: atDue, source: source, scope: scope,
            now: now + .seconds(300)))
        #expect(verified.groups == [earlier] && state.verified != nil)
        #expect(state.verify(wakeID: ticket.id, current: atDue, source: source, scope: scope,
            now: now + .seconds(301)) == nil)
    }

    private func waitPositiveIdleObservation(_ fixture: ProductionLazyFixture,
                                              coordinator: PassiveLazyStructuralPanelRuntime,
                                              mount: Mount,
                                              line: Int = #line,
                                              matches: (PassiveLazyIdleEncounterTracker.Observation) -> Bool)
        async throws -> PassiveLazyIdleEncounterTracker.Observation {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            fixture.onLazyViewportWake?()
            if let observation = coordinator.idleObservation.current, matches(observation) { return observation }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        let current = coordinator.idleObservation.current
        Issue.record("No positive viewport at \(line), seen \(current?.encounteredGroups.count ?? -1), visible \(current?.observedGroups.count ?? -1), bottom \(current?.viewport.isAtPhysicalBottom == true)")
        throw PositiveIdleFixtureError.noNativeProof
    }

    private enum PositiveIdleFixtureError: Error { case noNativeProof }

    @Test("Actual lazy resident explicit target waits for full native body; physical input cancels its ticket",
          arguments: [false, true])
    func lazyResidentCoordinatorExplicitTarget(vetoBeforeAcknowledgement: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("p01-native-seek-\(UUID())")
        let fixture = try ProductionLazyFixture(projectRoot: root.path)
        let coordinator = PassiveLazyStructuralPanelRuntime()
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = fixture.baseScope.owner.chatID
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        for item in fixture.all {
            try db.insertMessage(id: item.id, sessionId: session, role: item.role == .user ? "user" : "assistant",
                                 content: item.content, isFinished: true)
        }
        let generation = try #require(db.startupReadReceipt)
        let raw = bridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        let rawIDs = raw.map(\.id), canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let canonicalIDs = canonical.messages.map(\.id), source = fixture.sourceRevision
        try #require(raw.count == 60 && canonical.count == 60 && bridge.messageCount(sessionId: session) == 300)
        let full = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: canonicalIDs, ledger: fixture.ledger)
        fixture.publication = try #require(full)
        fixture.feed = canonical
        try #require(coordinator.recordPublication(fixture.publication))
        let mount = Mount(ProductionLazyContent(fixture: fixture))
        let scrollBridge = ChatScrollBridge.shared
        scrollBridge.detach()
        defer { coordinator.discard(native: fixture.runtime); fixture.runtime.suspend(); scrollBridge.detach(); mount.close() }
        let last = try #require(rawIDs.last)
        let first = try await settled(mount, rowID: last) { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / first.backingScale
        try move(scroll, from: first.offsetY, to: first.maxOffsetY)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        let tail = try #require(fixture.runtime.registry.sample(rowID: last, stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try #require(tail.isAtPhysicalBottom)
        let capture = try #require(PassiveStructuralSpanReceipt.capture(raw: raw, displayed: canonical,
            owner: fixture.baseScope.owner, projectRoot: root.path, revision: source, protectedIDs: []))
        let spanValue = try db.readBoundedLocalDisplayTail(sessionID: session, expectedGeneration: generation)
        let span = try #require(spanValue)
        let receipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(span: span, requested: capture, current: capture))
        let evidence = try #require(PassiveChatPresentationWindow.Evidence.validated(receipt: receipt,
            canonical: canonical, owner: fixture.baseScope.owner, projectRoot: root.path, sourceRevision: source,
            protectedDisplayIDs: [], confirmedBottom: tail.isAtPhysicalBottom, searchingOrSeeking: false))
        let window = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
        let installed = coordinator.installCandidate(window: window, sourceRevision: source, scope: fixture.baseScope,
            rawIDs: receipt.canonicalRawIDs, hiddenRawIDs: receipt.hiddenRawIDs, bridge: bridge, generation: generation)
        try #require(installed)
        let trimID = try #require(coordinator.beginTrim(native: fixture.runtime, ledger: fixture.ledger))
        #expect(coordinator.trimID == trimID)
        let prepared = coordinator.prepareBody(native: fixture.runtime, ledger: fixture.ledger)
        try #require(prepared)
        let shortened = try #require(coordinator.window)
        let shown = shortened.presentation(canonical: canonical, owner: fixture.baseScope.owner)
        let projected = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: shown.messages.map(\.id), ledger: fixture.ledger, structuralWindow: shortened)
        fixture.publication = try #require(projected)
        fixture.feed = shown
        try #require(coordinator.recordPublication(fixture.publication))
        _ = try await settled(mount, rowID: last) { $0.rowVisible }
        let trimAck = coordinator.acknowledgeTrim(publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger)
        try #require(trimAck == .confirmed && coordinator.hasHiddenRows && shown.count == 20)

        let targetID = "prod-u121"
        try #require(canonicalIDs.contains(targetID) && !shown.messages.map(\.id).contains(targetID))
        let inputOwner = PassiveStructuralPanelRuntime()
        inputOwner.enter(.init(owner: fixture.baseScope.owner, projectRoot: root.path, hydrationVisitID: fixture.baseScope.hydrationVisitID))
        inputOwner.noteInteraction() // original explicit navigator click's interaction ticket
        let nav = try #require(coordinator.beginNavigation(targetID: targetID, intent: .navigator,
            interactionID: inputOwner.interactionID, native: fixture.runtime))
        let authority = nav.pending.authority
        #expect(nav.fullWindow.presentedIDs == canonicalIDs && coordinator.window == nil)
        #expect(!coordinator.navigationStillPublished(authority, interactionID: inputOwner.interactionID))
        #expect(coordinator.acknowledgeNavigation(publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger) == nil)
        #expect(fixture.explicitProxyCount == 0)
        // Same exact raw/source, full canonical ordinary body. No active seek,
        // store paging, stock bridge compensation, provider or user action.
        let navPub = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: canonicalIDs, ledger: fixture.ledger)
        fixture.publication = try #require(navPub)
        fixture.feed = canonical
        try #require(coordinator.recordPublication(fixture.publication))
        let deadline = ContinuousClock.now + .seconds(5)
        var local: PassiveLazyNativeRowSample?
        repeat {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            local = fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger)
            if local != nil { break }
            try await Task.sleep(for: .milliseconds(8))
        } while ContinuousClock.now < deadline
        let mounted = try #require(local)
        try #require(mounted.lease == tail.lease && mounted.mapping == tail.mapping)
        #expect(fixture.explicitProxyCount == 0 && !coordinator.navigationStillPublished(authority, interactionID: inputOwner.interactionID))
        if vetoBeforeAcknowledgement {
            // A physical one-pixel reader movement after the body is issued,
            // plus the existing passive input retirement, denies stale target motion.
            let signedPixel = mounted.offsetY >= pixel ? -pixel : pixel
            try move(scroll, from: mounted.offsetY, to: mounted.offsetY + signedPixel)
            let moved = try #require(fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger))
            try #require(abs(moved.offsetY - mounted.offsetY - signedPixel) < 0.01)
            inputOwner.noteInteraction()
            coordinator.discard(native: fixture.runtime)
            #expect(coordinator.acknowledgeNavigation(publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger) == nil)
            #expect(!coordinator.navigationStillPublished(authority, interactionID: inputOwner.interactionID))
            #expect(fixture.explicitProxyCount == 0 && fixture.feed.count == 60)
            let afterVeto = try #require(fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger))
            #expect(afterVeto.mapping == moved.mapping && abs(afterVeto.offsetY - moved.offsetY) < 0.01)
            print("P01 explicit resident target veto pixel=\(pixel) movement=\(moved.offsetY - mounted.offsetY) proxy=0")
        } else {
            let pending = try #require(coordinator.acknowledgeNavigation(publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger))
            #expect(pending.authority.ticket.targetID == targetID)
            try #require(coordinator.navigationStillPublished(pending.authority, interactionID: inputOwner.interactionID))
            #expect(!coordinator.navigationStillPublished(pending.authority, interactionID: UUID()))
            #expect(coordinator.acknowledgeNavigation(publication: fixture.publication, native: fixture.runtime, ledger: fixture.ledger) == nil)
            // This fixture's existing explicit local ScrollViewReader proxy is
            // invoked only after the production coordinator's real native receipt.
            fixture.requestedID = pending.authority.ticket.targetID
            let reached = try await settled(mount, rowID: targetID) { $0.rowVisible && abs($0.rowTopInViewport) < pixel }
            #expect(fixture.explicitProxyCount == 1 && fixture.nativeProxyCount == 0)
            #expect(coordinator.navigationStillPublished(pending.authority, interactionID: inputOwner.interactionID))
            print("P01 explicit resident target=\(targetID) actualY=\(reached.rowTopInViewport) proxy=\(fixture.explicitProxyCount)")
        }
        #expect(fixture.publication.rawIDs == rawIDs && fixture.publication.stamp.sourceRevision == source)
        #expect(bridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail).map(\.id) == rawIDs)
        #expect(db.startupReadReceipt == generation && bridge.messageCount(sessionId: session) == 300)
        #expect(scrollBridge.prependAnchor == nil && scrollBridge.prependRowAnchor == nil)
    }

    private func productionLazyReading(_ fixture: ProductionLazyFixture, mount: Mount,
                                       anchorID: String, delta: CGFloat) async throws -> Geometry {
        _ = try await settled(mount, rowID: "prod-a149") { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let document = try #require(scroll.documentView)
        ChatScrollBridge.shared.attach(from: document)
        fixture.requestedID = anchorID
        let top = try await settled(mount, rowID: anchorID) { $0.rowVisible && abs($0.rowTopInViewport) < 1 }
        let pixel = 1 / top.backingScale
        try move(scroll, from: top.offsetY, to: top.offsetY + ceil(delta / pixel) * pixel)
        return try await settled(mount, rowID: anchorID) {
            $0.rowVisible && $0.rowTopInViewport < -(delta - pixel) && $0.maxOffsetY - $0.offsetY >= pixel
        }
    }

    private func productionLazyVisibleY(_ mount: Mount, rowID: String) -> CGFloat? {
        guard let scroll = scrolls(in: mount.host).first, let document = scroll.documentView else { return nil }
        let markerID = "passive-reveal-" + rowID
        let markers = productionLazyMarkers(in: document, markerID: markerID)
        guard markers.count == 1, let row = markers.first, row.window === mount.window,
              row.enclosingScrollView === scroll, !row.isHiddenOrHasHiddenAncestor else { return nil }
        let clip = scroll.contentView
        let rect = row.convert(row.bounds, to: clip), overlap = rect.intersection(clip.bounds)
        guard !overlap.isNull && overlap.width > 0 && overlap.height > 0 else { return nil }
        let y = clip.isFlipped ? rect.minY - clip.bounds.minY : clip.bounds.maxY - rect.maxY
        return y.isFinite ? y : nil
    }

    private func productionLazyMarkers(in node: NSView, markerID: String) -> [NSView] {
        let own = node.identifier?.rawValue == markerID ? [node] : []
        return own + node.subviews.flatMap { productionLazyMarkers(in: $0, markerID: markerID) }
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Native lazy trim retains the whole protected old request or refuses to trim the first protected request",
          arguments: [120, 135])
    func nativeLazyProtectedResidentGroup(protectedGroup: Int) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lazy-protected-" + UUID().uuidString)
        let fixture = try ProductionLazyFixture(projectRoot: root.path)
        let session = fixture.baseScope.owner.chatID
        let database = DatabaseManager.createInMemory()
        try #require(database.isInMemory && database.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        try database.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try database.insertSession(id: session, projectId: "fixture", title: "Fixture", directory: root.path)
        for item in fixture.all {
            try database.insertMessage(id: item.id, sessionId: session, role: item.role == .user ? "user" : "assistant",
                                       content: item.content, isFinished: true)
        }
        let raw = bridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        let rawIDs = raw.map(\.id), canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let generation = try #require(database.startupReadReceipt)
        let initialIDs = Array(fixture.all.suffix(60)).map(\.id)
        try #require(rawIDs == initialIDs && canonical.messages.map(\.id) == rawIDs)
        try #require(bridge.messageCount(sessionId: session) == 300)
        let source = fixture.sourceRevision, owner = fixture.baseScope.owner
        let initial = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
            rawIDs: rawIDs, displayedIDs: rawIDs, ledger: fixture.ledger)
        let canonicalPublication = try #require(initial)
        fixture.publication = canonicalPublication
        fixture.feed = canonical
        let mount = Mount(ProductionLazyContent(fixture: fixture))
        let scrollBridge = ChatScrollBridge.shared
        scrollBridge.detach()
        defer { fixture.runtime.suspend(); scrollBridge.detach(); mount.close() }
        let last = try #require(rawIDs.last)
        let first = try await settled(mount, rowID: last) { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / first.backingScale
        try move(scroll, from: first.offsetY, to: first.maxOffsetY)
        _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        let bottom = try #require(fixture.runtime.registry.sample(rowID: last,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        try #require(bottom.isAtPhysicalBottom)

        // Protect exactly one synthetic saved old assistant row; no application
        // action, user pin, pending approval, data mutation or eviction is invoked.
        let protectedID = "prod-a\(protectedGroup)", protectedUserID = "prod-u\(protectedGroup)"
        let old = try #require(PassiveStructuralSpanReceipt.capture(raw: raw, displayed: canonical,
            owner: owner, projectRoot: root.path, revision: source, protectedIDs: []))
        let protected = try #require(PassiveStructuralSpanReceipt.capture(raw: raw, displayed: canonical,
            owner: owner, projectRoot: root.path, revision: source, protectedIDs: [protectedID]))
        let spanValue = try database.readLocalDisplayHistorySpan(sessionID: session,
            userAnchorCount: raw.lazy.filter { $0.role == .user }.count)
        let span = try #require(spanValue)
        let unprotectedReceipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
            span: span, requested: old, current: old))
        #expect(unprotectedReceipt.hiddenRawIDs.count == 40)
        // A previously captured unprotected read cannot authorize the new
        // protected publication, even though the SQLite snapshot is unchanged.
        let stale = PassiveStructuralSpanReceipt.validateCanonicalTailSpan(span: span, requested: old, current: protected)
        #expect(stale == nil)
        let receipt = try #require(PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
            span: span, requested: protected, current: protected))
        let hiddenCount = (protectedGroup - 120) * 2
        let expected = Array(rawIDs.dropFirst(hiddenCount))
        #expect(receipt.hiddenRawIDs == Array(rawIDs.prefix(hiddenCount)))
        #expect(receipt.hiddenDisplayedIDs == receipt.hiddenRawIDs)
        let evidence = try #require(PassiveChatPresentationWindow.Evidence.validated(
            receipt: receipt, canonical: canonical, owner: owner, projectRoot: root.path, sourceRevision: source,
            protectedDisplayIDs: [protectedID], confirmedBottom: bottom.isAtPhysicalBottom, searchingOrSeeking: false))
        let window = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
        let projection = window.presentation(canonical: canonical, owner: owner)
        #expect(window.hiddenPrefixCount == hiddenCount && projection.messages.map(\.id) == expected)
        #expect(Array(expected.prefix(2)) == [protectedUserID, protectedID])
        #expect(projection.messages.filter { $0.role == .user }.count == 30 - hiddenCount / 2)

        let trim = PassiveLazyResidentTailTrim()
        if hiddenCount == 0 {
            #expect(!window.hasHiddenCanonicalRows)
            let denied = trim.arm(window: window, old: fixture.publication,
                registry: fixture.runtime.registry, ledger: fixture.ledger)
            #expect(denied == nil && fixture.publication == canonicalPublication && fixture.feed.count == 60)
        } else {
            let permit = try #require(trim.arm(window: window, old: fixture.publication,
                registry: fixture.runtime.registry, ledger: fixture.ledger))
            let mayPublish = trim.mayPublish(id: permit, old: fixture.publication,
                registry: fixture.runtime.registry, ledger: fixture.ledger)
            try #require(mayPublish)
            let projected = fixture.runtime.stageBody(scope: fixture.baseScope, sourceRevision: source,
                rawIDs: rawIDs, displayedIDs: expected, ledger: fixture.ledger, structuralWindow: window)
            fixture.publication = try #require(projected)
            fixture.feed = projection
            _ = try await settled(mount, rowID: last) { $0.rowVisible }
            let outcome = trim.acknowledge(id: permit, new: fixture.publication,
                registry: fixture.runtime.registry, ledger: fixture.ledger)
            try #require(outcome == .confirmed)
            _ = try await settled(mount, rowID: last) { $0.rowVisible && abs($0.maxOffsetY - $0.offsetY) < pixel }
        }

        // Inspect both protected group rows in the actual offscreen native tree.
        // This local fixture seek is not a real application navigation action.
        fixture.requestedID = protectedUserID
        _ = try await settled(mount, rowID: protectedUserID) { $0.rowVisible }
        _ = try await settled(mount, rowID: protectedID) { $0.rowVisible }
        let user = try #require(fixture.runtime.registry.sample(rowID: protectedUserID,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        let assistant = try #require(fixture.runtime.registry.sample(rowID: protectedID,
            stamp: fixture.publication.stamp, ledger: fixture.ledger))
        #expect(user.lease == bottom.lease && assistant.lease == user.lease && user.mapping == assistant.mapping)
        #expect(user.viewportY < assistant.viewportY && fixture.explicitProxyCount == 1)
        #expect(fixture.nativeProxyCount == 0 && !fixture.runtime.hasPendingPage)
        #expect(fixture.publication.rawIDs == rawIDs && fixture.publication.displayedIDs == expected)
        let stored = try database.getMessagesBySession(sessionId: session)
        let reread = bridge.loadMessageTail(sessionId: session, take: ChatWindowLogic.initialTail)
        #expect(stored.map(\.id) == fixture.all.map(\.id) && bridge.messageCount(sessionId: session) == 300)
        #expect(reread.map(\.id) == rawIDs && reread.map(\.content) == raw.map(\.content))
        #expect(database.startupReadReceipt == generation && !FileManager.default.fileExists(atPath: root.path))
        print("P01 protected native group=\(protectedGroup) raw=\(rawIDs.count) shown=\(expected.count)")
    }
}
