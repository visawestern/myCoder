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

/// Actual in-memory ordinary resident fixture and its existing same-document
/// markers. The transferred read-only rows are never inserted into its store.
@MainActor
@Observable
private final class InlineAnchorNativeFixture {
    let ordinary: LatestTenNativeFixture
    let state = PassiveInlineHistoryState()
    let transaction = PassiveInlineHistoryAnchorTransaction()
    let scrollHandle = PassiveChatScrollHandle.directFixture()
    let request: PassiveInlineHistoryRequest
    var holdsNewPage = false
    var requestedID: String?
    var requestedPreview: PassiveInlinePreviewRowKey?
    @ObservationIgnored var proxyCount = 0

    init() throws {
        let ordinary = try LatestTenNativeFixture()
        self.ordinary = ordinary
        let original = try ordinary.navigationCapture()
        let holder = WorkspacePassiveVisualHistoryPresentation(ownerID: ordinary.owner.windowID, bridge: ordinary.bridge)
        let source = try #require(holder.source(sceneID: ordinary.owner.windowID, bridge: ordinary.bridge))
        request = .init(holder: holder, capture: .init(source: source, scope: original.scope,
            bridge: original.bridge, rawKeys: original.rawKeys, windowStart: original.windowStart,
            nativeStamp: original.nativeStamp))
    }

    func ownerCurrent() -> Bool {
        let capture = request.capture, fixture = ordinary
        return fixture.publication.stamp == capture.nativeStamp && fixture.sourceRevision == capture.scope.sourceRevision
            && fixture.store.partsHydrationVisitID == capture.scope.hydrationVisitID
            && fixture.store.visibleWindowStart == capture.windowStart
            && PassiveVisualHistorySource.residentKeys(fixture.store.messages) == capture.rawKeys
    }

    func reserve() -> PassiveInlineHistoryAnchorTransaction.Reservation? {
        transaction.reserve(state: state, request: request, runtime: ordinary.runtime, ledger: ordinary.ledger,
                            scrollHandle: scrollHandle, isCurrent: ownerCurrent)
    }

    func reserveContinuation(pageID: UUID) -> PassiveInlineHistoryAnchorTransaction.Reservation? {
        transaction.reserveContinuation(pageID: pageID, state: state, request: request,
            runtime: ordinary.runtime, ledger: ordinary.ledger, scrollHandle: scrollHandle, isCurrent: ownerCurrent)
    }

    func readOlder(_ reservation: PassiveInlineHistoryAnchorTransaction.Reservation) async {
        await state.readContinuation(reservation.permit, request: request, isCurrent: ownerCurrent)
    }

    func read(_ reservation: PassiveInlineHistoryAnchorTransaction.Reservation) async {
        await state.readAdjacent(reservation.permit, request: request, isCurrent: ownerCurrent)
    }

    func publish(_ reservation: PassiveInlineHistoryAnchorTransaction.Reservation) -> Bool {
        transaction.publish(reservation, state: state, request: request, isCurrent: ownerCurrent)
    }

    func cleanup() {
        transaction.leave(pageID: transaction.publishedPage?.id, reservationID: transaction.currentReservationID)
        state.cancel()
        ordinary.subscription?.cancel()
        ordinary.runtime.suspend()
    }
}

@MainActor
private struct InlineAnchorResidentLeaf: SwiftUI.View, Equatable {
    let message: Message
    let sessionID: String
    let root: String
    let pair: Int?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message.id.utf8.elementsEqual(rhs.message.id.utf8)
            && lhs.message.content == rhs.message.content && lhs.pair == rhs.pair
            && lhs.sessionID.utf8.elementsEqual(rhs.sessionID.utf8)
    }

    var body: some SwiftUI.View {
        MessageRow(message: message, projectRoot: root, sessionID: sessionID, pairIndex: pair, theme: .dark)
            .background {
                NativePassiveEagerRevealControllerTests.Marker(id: message.id)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

@MainActor
private struct InlineAnchorNativeContent: SwiftUI.View {
    let fixture: InlineAnchorNativeFixture
    @State private var viewportHeight = NativePassiveEagerRevealControllerTests.viewportHeight

    var body: some SwiftUI.View {
        let ordinary = fixture.ordinary, publication = ordinary.publication
        let scope = fixture.request.capture.scope
        let page = fixture.holdsNewPage ? nil : fixture.transaction.page(scope: scope, nativeStamp: publication.stamp)
        ScrollViewReader { proxy in
            ScrollView {
                PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                    capture: ordinary.capture, boundOwner: nil, loadingIndicator: { EmptyView() }, rows: {
                        PassiveVisualHistoryRows.makeInline(page, language: .english,
                                                             registry: fixture.transaction.previewRegistry)
                        PassiveChatFeedSurface.makeRows(feed: ordinary.feed, frameStamp: nil,
                            lazyPrepend: (registry: ordinary.runtime.registry, stamp: publication.stamp),
                            confirmedChatID: { ordinary.capture.chatID }, separator: { _ in Color.clear.frame(height: 1) },
                            row: { message, pair in
                                InlineAnchorResidentLeaf(message: message, sessionID: ordinary.owner.chatID,
                                    root: ordinary.scope.projectRoot, pair: pair)
                            })
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    })
                    .background(PassiveChatRemountMarker(ledger: ordinary.ledger, scope: ordinary.remountScope,
                        onViewportTransition: {
                            if let pageID = fixture.transaction.publishedPage?.id {
                                fixture.transaction.layoutChanged(pageID: pageID)
                            }
                        }).allowsHitTesting(false).accessibilityHidden(true))
            }
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                onUserScroll: {
                    if let id = fixture.transaction.currentReservationID {
                        fixture.transaction.noteInteraction(reservationID: id)
                    }
                }))
            .environment(\.passiveTextPoolOwnerID, ordinary.owner.windowID)
            .environment(\.chatExportWindowID, ordinary.owner.windowID)
            .onChange(of: page?.id) { _, id in
                guard let id else { return }
                fixture.transaction.acknowledgeInlineBody(pageID: id, isCurrent: fixture.ownerCurrent,
                    proxy: { target, anchor in
                        fixture.proxyCount += 1
                        switch target {
                        case .canonical(let rowID): proxy.scrollTo(rowID, anchor: anchor)
                        case .preview(let key): proxy.scrollTo(key, anchor: anchor)
                        }
                    })
            }
            .onChange(of: fixture.requestedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
            .onChange(of: fixture.requestedPreview) { _, key in
                if let key { proxy.scrollTo(key, anchor: .top) }
            }
        }
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Latest-ten inline history preserves both anchors across normal and delayed first layout",
          arguments: [false, true])
    func nativeInlineHistoryAnchorPublication(delayedBody: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try InlineAnchorNativeFixture()
        await fixture.state.prepare(fixture.request, isCurrent: fixture.ownerCurrent)
        try #require(fixture.state.phase == .ready)
        #expect(fixture.state.intervalRowCount == 106 && fixture.state.unreadPrefixCount == 46 && fixture.state.stagedRows.isEmpty)
        let mount = Mount(InlineAnchorNativeContent(fixture: fixture))
        let stock = ChatScrollBridge.shared
        stock.detach()
        defer { fixture.cleanup(); stock.detach(); mount.close() }
        let scroll = try await placeInlineReader(fixture, mount: mount)
        let document = try #require(scroll.documentView)
        let ordinary = fixture.ordinary, stamp = ordinary.publication.stamp
        let old = try #require(ordinary.runtime.registry.visibleAnchor(stamp: stamp, ledger: ordinary.ledger))
        let pixel = 1 / old.scale
        let raw = ordinary.store.messages
        try #require(!old.isAtPhysicalBottom && raw.count == 60)
        try #require(fixture.transaction.publishedPage == nil)
        let reservation = try #require(fixture.reserve())
        await fixture.read(reservation)
        try #require(fixture.state.phase == .staged && fixture.state.stagedRows.count == 40)
        fixture.holdsNewPage = delayedBody
        try #require(fixture.publish(reservation))
        if delayedBody {
            try await Task.sleep(for: .milliseconds(720))
            try #require(fixture.transaction.outcome == .awaitingBody)
            fixture.holdsNewPage = false
        }
        #expect(!fixture.publish(reservation))
        let page = try #require(fixture.transaction.publishedPage)
        #expect(page.rows.map(\.index) == Array(6..<46) && fixture.state.stagedRows.isEmpty)
        try await waitInlineOutcome(fixture, mount: mount)
        try #require(fixture.transaction.outcome == .preserved)
        let settledReading = try await settled(mount, rowID: old.rowID) {
            $0.rowVisible && abs($0.rowTopInViewport - old.viewportY) < pixel
        }
        let confirmed = try #require(ordinary.runtime.registry.sample(rowID: old.rowID, stamp: stamp, ledger: ordinary.ledger))
        #expect(abs(confirmed.viewportY - old.viewportY) < pixel && !confirmed.isAtPhysicalBottom)
        #expect(confirmed.mapping == old.mapping && confirmed.lease == old.lease)
        #expect(settledReading.maxOffsetY - old.maxOffsetY >= pixel)
        #expect(fixture.proxyCount <= 1 && !fixture.transaction.hasPendingPresentation)
        #expect(scrolls(in: mount.host).first === scroll && scroll.documentView === document)
        // A preview row cannot acquire a canonical row marker. The normal
        // local store, actions and raw source revision were untouched.
        let first = try #require(page.rows.first)
        #expect(ordinary.runtime.registry.sample(rowID: first.messageID, stamp: stamp, ledger: ordinary.ledger) == nil)
        try assertInlineSourceUnchanged(fixture, raw: raw)
        fixture.transaction.acknowledgeBody(pageID: page.id, isCurrent: {
            Issue.record("Spent body acknowledgement reached owner check")
            return true
        }, proxy: { _, _ in Issue.record("Spent body issued another proxy") })
        fixture.transaction.leave(pageID: UUID(), reservationID: nil)
        #expect(fixture.transaction.publishedPage?.id == page.id)

        // The first page has only six unread predecessors remaining in the
        // original 106 logical range. Seek its first real preview row and
        // perform the next explicit inspection with its own native key.
        #expect(page.logicalRowCount == 106 && page.unreadPrefixCount == 6 && page.hasOlder)
        let reading = try await placeInlinePreviewReader(fixture, page: page, mount: mount, scroll: scroll)
        let previewRegistry = fixture.transaction.previewRegistry
        let oldKey = try #require(page.target(nativeID: reading.rowID))
        let continuation = try #require(fixture.reserveContinuation(pageID: page.id))
        await fixture.readOlder(continuation)
        try #require(fixture.state.phase == .staged && fixture.state.stagedRows.count == 6)
        let applied = fixture.publish(continuation)
        if !applied {
            print("P01 continuation rejected: \(fixture.transaction.lastPublishRejection ?? "unknown"), phase=\(fixture.state.phase), unread=\(fixture.state.unreadPrefixCount)")
        }
        try #require(applied)
        let full = try #require(fixture.transaction.publishedPage)
        #expect(full.id != page.id && full.previewStamp == page.previewStamp)
        #expect(full.rows.map(\.index) == Array(0..<46) && full.unreadPrefixCount == 0 && !full.hasOlder)
        #expect(full.rows.map(\.messageID) + raw.map(\.id) == ordinary.expected)
        #expect(full.target(nativeID: reading.rowID) == oldKey)
        try await waitInlineOutcome(fixture, mount: mount)
        try #require(fixture.transaction.outcome == .preserved)
        let restored = try await waitPreviewAnchor(fixture, stamp: full.previewStamp, rowID: reading.rowID,
                                                   mount: mount)
        #expect(abs(restored.viewportY - reading.viewportY) < 1 / reading.scale)
        #expect(restored.mapping == reading.mapping && restored.lease == reading.lease)
        #expect(previewRegistry.sample(rowID: reading.rowID, stamp: full.previewStamp, ledger: ordinary.ledger) != nil)
        #expect(fixture.proxyCount <= 2 && fixture.reserveContinuation(pageID: page.id) == nil)
        #expect(fixture.reserveContinuation(pageID: full.id) == nil)
        #expect(scrolls(in: mount.host).first === scroll && scroll.documentView === document)
        try assertInlineSourceUnchanged(fixture, raw: raw)
        print("P01 inline: logical=\(full.logicalRowCount) saved=\(full.rows.count) canonical=\(raw.count), proxies=\(fixture.proxyCount)")
    }

    @Test("One real physical pixel away and back invalidates the original read epoch before inline publication")
    func nativeInlineHistoryMovementVeto() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try InlineAnchorNativeFixture()
        await fixture.state.prepare(fixture.request, isCurrent: fixture.ownerCurrent)
        try #require(fixture.state.phase == .ready)
        let mount = Mount(InlineAnchorNativeContent(fixture: fixture))
        let stock = ChatScrollBridge.shared
        stock.detach()
        defer { fixture.cleanup(); stock.detach(); mount.close() }
        let scroll = try await placeInlineReader(fixture, mount: mount)
        let ordinary = fixture.ordinary, stamp = ordinary.publication.stamp, ledger = ordinary.ledger
        let raw = ordinary.store.messages, registry = ordinary.runtime.registry
        let old = try #require(registry.visibleAnchor(stamp: stamp, ledger: ledger))
        let native = try #require(ledger.currentLazyViewport(lease: old.lease))
        let pixel = 1 / old.scale
        // Competing exact registry observer must not be stolen by inline data.
        let observed = try #require(registry.observeCurrentBody(stamp: stamp, onChange: {}))
        #expect(fixture.reserve() == nil)
        registry.clearObservation(observed)
        let reservation = try #require(fixture.reserve())
        await fixture.read(reservation)
        try #require(fixture.state.phase == .staged)
        try #require(old.offsetY + pixel < old.maxOffsetY)
        try move(scroll, from: old.offsetY, to: old.offsetY + pixel)
        let away = try #require(ledger.currentLazyViewport(lease: old.lease))
        #expect(abs(away.sample.offsetY - native.sample.offsetY - pixel) < pixel)
        try move(scroll, from: away.sample.offsetY, to: old.offsetY)
        let returned = try #require(ledger.currentLazyViewport(lease: old.lease))
        #expect(abs(returned.sample.offsetY - native.sample.offsetY) < pixel)
        try #require(returned.epoch != native.epoch)
        #expect(!fixture.publish(reservation))
        #expect(fixture.transaction.outcome == .cancelled && fixture.transaction.publishedPage == nil)
        #expect(fixture.state.stagedRows.isEmpty && fixture.proxyCount == 0)
        try assertInlineSourceUnchanged(fixture, raw: raw)
    }

    @Test("A real postpublication physical pixel input vetoes deferred correction; a stale source retains hidden geometry only")
    func nativeInlinePostPublicationVetoAndRevocation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try InlineAnchorNativeFixture()
        await fixture.state.prepare(fixture.request, isCurrent: fixture.ownerCurrent)
        let mount = Mount(InlineAnchorNativeContent(fixture: fixture))
        let stock = ChatScrollBridge.shared
        stock.detach()
        defer { fixture.cleanup(); stock.detach(); mount.close() }
        let scroll = try await placeInlineReader(fixture, mount: mount)
        let ordinary = fixture.ordinary, stamp = ordinary.publication.stamp
        let old = try #require(ordinary.runtime.registry.visibleAnchor(stamp: stamp, ledger: ordinary.ledger))
        let reservation = try #require(fixture.reserve())
        await fixture.read(reservation)
        try #require(fixture.publish(reservation))
        let page = try #require(fixture.transaction.publishedPage)
        let before = try #require(ordinary.ledger.currentLazyViewport(lease: old.lease))
        let pixel = 1 / before.sample.scale
        try move(scroll, from: before.sample.offsetY, to: before.sample.offsetY + pixel)
        let moved = try #require(ordinary.ledger.currentLazyViewport(lease: old.lease))
        try #require(abs(moved.sample.offsetY - before.sample.offsetY - pixel) < pixel / 2)
        // This is the same exact local input cancellation the ordinary native
        // scroll callback delivers, after actual measurable physical movement.
        fixture.transaction.noteInteraction(reservationID: reservation.id)
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.transaction.outcome == .retainedUnconfirmed && fixture.proxyCount == 0)
        #expect(fixture.transaction.publishedPage?.contentAuthorized == true)
        let reading = try await placeInlinePreviewReader(fixture, page: page, mount: mount, scroll: scroll)
        let document = try #require(scroll.documentView)
        let key = try #require(page.target(nativeID: reading.rowID))
        let oldGeometry = try #require(inertPreviewGeometry(key, scope: page.scope, mount: mount, scroll: scroll))
        try ordinary.writeUnrelatedEpochChange()
        let hidden = try #require(fixture.transaction.publishedPage)
        #expect(!hidden.contentAuthorized && hidden.rows.isEmpty && hidden.geometryRowCount == 40 && !hidden.hasOlder)
        fixture.transaction.scheduleRevocationCheck(pageID: page.id)
        let deadline = ContinuousClock.now + .seconds(3)
        while fixture.transaction.previewRegistry.stamp != nil && ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(fixture.transaction.previewRegistry.stamp == nil)
        mount.host.layoutSubtreeIfNeeded()
        mount.window.displayIfNeeded()
        let sameRow = try await waitInertGeometry(key, scope: page.scope, mount: mount, scroll: scroll)
        let after = try #require(ordinary.ledger.currentLazyViewport(lease: reading.lease))
        #expect(abs(after.sample.offsetY - reading.offsetY) < 1 / reading.scale)
        #expect(abs(sameRow.minY - oldGeometry.minY) < 1 / reading.scale)
        #expect(abs(sameRow.height - oldGeometry.height) < 1 / reading.scale)
        // Lazy estimated content extent is not itself a reading jump. Verify
        // the actual visible inert row and native clip, report extent separately.
        print("P01 inert visible anchor deltaPt=\(sameRow.minY - oldGeometry.minY), lazy extent deltaPt=\(after.sample.maxOffsetY - reading.maxOffsetY)")
        #expect(scroll.documentView === document && fixture.proxyCount == 0)
        #expect(fixture.reserveContinuation(pageID: page.id) == nil)
    }

    private func placeInlinePreviewReader(_ fixture: InlineAnchorNativeFixture, page: PassiveInlineHistoryPresentation,
                                          mount: Mount, scroll: NSScrollView) async throws -> PassiveLazyNativeRowSample {
        let first = try #require(page.rows.first)
        let key = PassiveInlinePreviewRowKey(pageID: page.id, index: first.index, messageID: Data(first.messageID.utf8))
        fixture.requestedPreview = key
        let initial = try await waitPreviewAnchor(fixture, stamp: page.previewStamp,
                                                 rowID: "\(page.id.uuidString):\(first.index)", mount: mount)
        let pixel = 1 / initial.scale
        try move(scroll, from: initial.offsetY, to: initial.offsetY + ceil(12 / pixel) * pixel)
        return try await waitPreviewAnchor(fixture, stamp: page.previewStamp, rowID: initial.rowID, mount: mount)
    }

    private func waitPreviewAnchor(_ fixture: InlineAnchorNativeFixture, stamp: PassiveLazyPrependStamp,
                                   rowID: String, mount: Mount) async throws -> PassiveLazyNativeRowSample {
        let deadline = ContinuousClock.now + .seconds(5)
        var prior: PassiveLazyNativeRowSample?
        var epoch: UInt64?, consecutive = 0
        while ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let sample = fixture.transaction.previewRegistry.sample(rowID: rowID, stamp: stamp,
                ledger: fixture.ordinary.ledger), !sample.isAtPhysicalBottom,
               let viewport = fixture.ordinary.ledger.currentLazyViewport(lease: sample.lease) {
                consecutive = prior == sample && epoch == viewport.epoch ? consecutive + 1 : 0
                if consecutive >= 3 { return sample }
                prior = sample
                epoch = viewport.epoch
            } else {
                prior = nil
                epoch = nil
                consecutive = 0
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw CocoaError(.coderInvalidValue)
    }

    private func inertPreviewGeometry(_ key: PassiveInlinePreviewRowKey, scope: PassiveVisualHistoryScope,
                                      mount: Mount, scroll: NSScrollView) -> CGRect? {
        let expected = PassiveVisualHistoryMountedRowIdentity(scope: scope, index: key.index, messageID: key.messageID)
        let matches = inertPreviewMarkers(in: mount.host).filter { $0.identity == expected }
        guard matches.count == 1, let view = matches.first, view.window === mount.window,
              view.enclosingScrollView === scroll, let document = scroll.documentView,
              view.isDescendant(of: document), !view.isHiddenOrHasHiddenAncestor else { return nil }
        let clip = scroll.contentView, box = view.convert(view.bounds, to: clip)
        let overlap = box.intersection(clip.bounds)
        guard !overlap.isNull && overlap.width > 0 && overlap.height > 0 else { return nil }
        let y = clip.isFlipped ? box.minY - clip.bounds.minY : clip.bounds.maxY - box.maxY
        return CGRect(x: box.minX - clip.bounds.minX, y: y, width: box.width, height: box.height)
    }

    private func inertPreviewMarkers(in view: NSView) -> [NativePassiveVisualHistoryRowMarkerView] {
        let own = (view as? NativePassiveVisualHistoryRowMarkerView).map { [$0] } ?? []
        return own + view.subviews.flatMap { inertPreviewMarkers(in: $0) }
    }

    private func waitInertGeometry(_ key: PassiveInlinePreviewRowKey, scope: PassiveVisualHistoryScope,
                                   mount: Mount, scroll: NSScrollView) async throws -> CGRect {
        let deadline = ContinuousClock.now + .seconds(3)
        var previous: CGRect?
        while ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let geometry = inertPreviewGeometry(key, scope: scope, mount: mount, scroll: scroll) {
                if previous == geometry { return geometry }
                previous = geometry
            } else { previous = nil }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw CocoaError(.coderInvalidValue)
    }

    private func placeInlineReader(_ fixture: InlineAnchorNativeFixture, mount: Mount) async throws -> NSScrollView {
        let ordinary = fixture.ordinary
        let tail = try #require(ordinary.store.messages.last?.id)
        let first = try #require(ordinary.store.messages.first?.id)
        _ = try await settled(mount, rowID: tail) { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        ChatScrollBridge.shared.attach(from: try #require(scroll.documentView))
        fixture.requestedID = first
        let start = try await settled(mount, rowID: first) { $0.rowVisible && $0.maxOffsetY > 100 }
        let pixel = 1 / start.backingScale
        try move(scroll, from: start.offsetY, to: start.offsetY + ceil(28 / pixel) * pixel)
        _ = try await settled(mount, rowID: first) { $0.rowVisible && $0.offsetY < $0.maxOffsetY - pixel }
        return scroll
    }

    private func waitInlineOutcome(_ fixture: InlineAnchorNativeFixture, mount: Mount) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while fixture.transaction.hasPendingPresentation && ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        }
        try #require(!fixture.transaction.hasPendingPresentation)
    }

    private func assertInlineSourceUnchanged(_ fixture: InlineAnchorNativeFixture, raw: [Message]) throws {
        let ordinary = fixture.ordinary, actual = ordinary.store.messages
        #expect(fixture.ownerCurrent())
        #expect(actual.map(\.id) == raw.map(\.id) && actual.map(\.content) == raw.map(\.content))
        #expect(actual.map { $0.parts.map(\.id) } == raw.map { $0.parts.map(\.id) })
        #expect(actual.map(\.reasoning) == raw.map(\.reasoning))
        #expect(actual.map(\.isFinished) == raw.map(\.isFinished))
        #expect(ordinary.stockHookCount == 0 && !ordinary.runtime.hasPendingPage)
        #expect(ChatScrollBridge.shared.prependAnchor == nil && ChatScrollBridge.shared.prependRowAnchor == nil)
        #expect(ordinary.bridge.messageCount(sessionId: ordinary.owner.chatID) == 116)
        let sql = try #require(ordinary.database.db)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(fixture.request.holder.selection == nil)
    }
}
