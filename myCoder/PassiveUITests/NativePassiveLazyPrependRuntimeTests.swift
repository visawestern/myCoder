import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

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

    init() throws {
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture-production-lazy",
                                                displayGeneration: UUID())
        let scope = PassiveOrdinaryPrependRuntime.Geometry.Scope(owner: owner, projectRoot: "synthetic-production-lazy", hydrationVisitID: UUID())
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
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.remountScope)
                        .allowsHitTesting(false).accessibilityHidden(true))
            }
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                onUserScroll: { fixture.runtime.noteInteraction(expectedScope: publication.scope) }))
            .environment(\.passiveTextPoolOwnerID, fixture.baseScope.owner.windowID)
            .onChange(of: fixture.requestedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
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
