import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Actual passive eager/lazy runtime, local native marker and local scroll
/// handle. No app state, database, active history loading or system input.
@MainActor @Observable
private final class ScenePrependHandleFixture {
    enum Kind: Equatable { case eager, lazyFeed }
    let handle: PassiveChatScrollHandle
    let scope: PassiveOrdinaryPrependRuntime.Geometry.Scope
    let capture: PassiveChatDisplayCapture
    let feed: ChatFeedSnapshot
    let eager: PassiveOrdinaryPrependRuntime
    let lazyRuntime: PassiveLazyPrependRuntime
    let ledger: PassiveChatRemountLedger
    let eagerPublication: PassiveOrdinaryPrependRuntime.Publication?
    let lazyPublication: PassiveLazyPrependRuntime.Publication?
    private let readerOwner = NSObject()
    private let mountID = UUID()
    @ObservationIgnored var frames: [PassiveEagerAnchorFramePacket] = []
    var requestedID: String?

    init(handle: PassiveChatScrollHandle, kind: Kind) throws {
        let scene = try #require(handle.sceneID)
        let owner = ChatTurnDisplayPolicy.Owner(windowID: scene, chatID: "scene-prepend-fixture", displayGeneration: UUID())
        let scope = PassiveOrdinaryPrependRuntime.Geometry.Scope(owner: owner, projectRoot: "synthetic-scene-prepend",
                                                                  hydrationVisitID: UUID())
        let time = Date(timeIntervalSince1970: 42)
        let messages = (0..<30).flatMap { i in
            [Message(id: "u\(i)", role: .user, content: "Question \(i)", isFinished: true, timestamp: time),
             Message(id: "a\(i)", role: .assistant, content: "Answer \(i)", isFinished: true, timestamp: time)]
        }
        let feed = ChatFeedRenderLogic.snapshot(from: messages)
        let eager = PassiveOrdinaryPrependRuntime(), lazyPrepend = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        self.handle = handle
        self.scope = scope
        self.capture = PassiveChatDisplayCapture(chatID: owner.chatID, projectRoot: scope.projectRoot)
        self.feed = feed
        self.eager = eager
        lazyRuntime = lazyPrepend
        self.ledger = ledger
        if kind == .eager {
            let publication = eager.stageBody(baseScope: scope, sourceRevision: UUID(),
                rawIDs: messages.map(\.id), displayedIDs: feed.messages.map(\.id), scrollHandle: handle)
            let checked: PassiveOrdinaryPrependRuntime.Publication = try #require(publication)
            eagerPublication = checked
            lazyPublication = nil
        } else {
            eagerPublication = nil
            let publication = lazyPrepend.stageBody(scope: scope, sourceRevision: UUID(), rawIDs: messages.map(\.id),
                displayedIDs: feed.messages.map(\.id), ledger: ledger, scrollHandle: handle)
            let checked: PassiveLazyPrependRuntime.Publication = try #require(publication)
            lazyPublication = checked
        }
    }

    var remountScope: PassiveChatRemountLedger.Scope? {
        .init(sceneID: scope.owner.windowID, chatID: scope.owner.chatID, projectRoot: scope.projectRoot)
    }

    var callbacks: ChatScrollPresentationCallbacks {
        .init(sceneID: scope.owner.windowID, owner: readerOwner, mountID: mountID, handle: handle,
              anchorJumper: { _, _ in }, onScroll: { _ in }, onGeometryChange: {})
    }

    func appear() { handle.activatePresentation(owner: readerOwner, mountID: mountID) }
    func disappear() { handle.deactivatePresentation(owner: readerOwner, mountID: mountID) }

    func armEager() throws -> UUID {
        let request = try #require(eager.beginPage())
        let rowFrames = Dictionary(uniqueKeysWithValues: frames.filter { $0.kind == .row }.map { ($0.rowID, $0.rect) })
        try #require(eager.armWillPrepend(rowFrames: rowFrames))
        try #require(eager.hasOwnedLegacyRowLease)
        return request
    }
}

@MainActor
private struct ScenePrependHandleLeaf: View, Equatable {
    let id: String
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    var body: some View {
        NativePassiveEagerRevealControllerTests.Marker(id: id).frame(width: 240, height: 36)
    }
}

@MainActor
private struct ScenePrependHandleContent: View {
    let fixture: ScenePrependHandleFixture
    private let viewportHeight = NativePassiveEagerRevealControllerTests.viewportHeight

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                stack
                    .background {
                        ChatScrollProbe(presentation: fixture.callbacks).frame(width: 0, height: 0)
                    }
            }
            .chatScrollSpaceReporter()
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .environment(\.passiveTextPoolOwnerID, fixture.scope.owner.windowID)
            .onAppear { fixture.appear() }
            .onDisappear { fixture.disappear() }
            .onChange(of: fixture.requestedID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    @ViewBuilder
    private var stack: some View {
        if let publication = fixture.eagerPublication {
            ChatFeedStackLayout.make(usesEagerStack: true, viewportHeight: viewportHeight,
                loadingIndicator: { EmptyView() }, rows: {
                    ForEach(fixture.feed.messages) { message in
                        NativePassiveEagerRevealControllerTests.Marker(id: message.id)
                            .frame(width: 240, height: 36)
                            .id(message.id)
                            .chatRowFrameReporter(id: message.id, isUser: message.role == .user, passiveAnchorStamp: publication.stamp)
                    }
                    Color.clear.frame(height: 1)
                })
                .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.remountScope,
                    revealController: fixture.eager.geometry.controller, revealOwner: publication.stamp.owner)
                    .allowsHitTesting(false).accessibilityHidden(true))
                .passiveEagerAnchorContentExtent(stamp: publication.stamp)
                .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                    fixture.frames = packets
                    fixture.eager.scheduleFrames(packets, publication: publication)
                }
        } else if let publication = fixture.lazyPublication {
            PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                capture: fixture.capture, boundOwner: nil, loadingIndicator: { EmptyView() }, rows: {
                    PassiveChatFeedSurface.makeRows(feed: fixture.feed, frameStamp: nil,
                        lazyPrepend: (registry: fixture.lazyRuntime.registry, stamp: publication.stamp),
                        confirmedChatID: { fixture.capture.chatID }, separator: { _ in Color.clear.frame(height: 1) },
                        row: { message, _ in
                            ScenePrependHandleLeaf(id: message.id)
                        })
                    Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                })
                .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.remountScope)
                    .allowsHitTesting(false).accessibilityHidden(true))
        }
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Two real local prepend runtimes consult and retire only their owning stock handles")
    func localRuntimeStockLeaseIsolation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let a = try ScenePrependHandleFixture(handle: .scene(ownerID: UUID()), kind: .lazyFeed)
        let b = try ScenePrependHandleFixture(handle: .scene(ownerID: UUID()), kind: .eager)
        let first = Mount(ScenePrependHandleContent(fixture: a)), second = Mount(ScenePrependHandleContent(fixture: b))
        defer {
            a.lazyRuntime.suspend()
            b.eager.suspend()
            first.close()
            second.close()
        }
        try await scenePrependReading(a, mount: first)
        try await scenePrependReading(b, mount: second)
        let requestB = try b.armEager()
        #expect(b.eager.hasPendingPage && b.eager.hasOwnedLegacyRowLease && b.handle.hasLiveStockAnchor())
        #expect(!a.handle.hasLiveStockAnchor())
        let foreign = PassiveOrdinaryPrependRuntime()
        let unavailable = PassiveLazyPrependRuntime()
        let ids = a.feed.messages.map(\.id)
        #expect(foreign.stageBody(baseScope: a.scope, sourceRevision: UUID(),
            rawIDs: ids, displayedIDs: ids, scrollHandle: b.handle) == nil)
        #expect(unavailable.stageBody(scope: a.scope, sourceRevision: UUID(), rawIDs: ids,
            displayedIDs: ids, ledger: a.ledger, scrollHandle: .unavailable()) == nil)
        #expect(b.eager.hasOwnedLegacyRowLease)

        let requestA = try #require(a.lazyRuntime.beginPage())
        #expect(a.lazyRuntime.hasExactDirectPage(requestA, armed: false))
        try #require(a.lazyRuntime.armWillPrepend(requestID: requestA))
        #expect(a.lazyRuntime.hasExactDirectPage(requestA, armed: true))
        let publication = try #require(a.lazyPublication)
        let anchor = try #require(a.lazyRuntime.registry.visibleAnchor(stamp: publication.stamp, ledger: a.ledger))
        let stockA = try #require(a.handle.armPrependAnchorOwned(expectedMapping: anchor.mapping))
        #expect(a.handle.ownsLegacyPrepend(stockA))
        #expect(!a.lazyRuntime.hasExactDirectPage(requestA, armed: true))
        b.eager.noteInteraction()
        #expect(!b.eager.hasPendingPage && !b.eager.hasOwnedLegacyRowLease && !b.handle.hasLiveStockAnchor())
        #expect(a.handle.ownsLegacyPrepend(stockA))
        b.eager.finishPage(requestID: requestB, applied: false)
        #expect(a.handle.finishPrependIfOwned(stockA))
        a.lazyRuntime.noteInteraction()
        a.lazyRuntime.finishPage(requestID: requestA, applied: false)
    }

    @Test("A new native reader with the same scene handle rejects an old lazy receipt and retains its own eager lease")
    func localRuntimeRemountRejectsOldReceipt() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let handle = PassiveChatScrollHandle.scene(ownerID: UUID())
        let old = try ScenePrependHandleFixture(handle: handle, kind: .lazyFeed)
        let first = Mount(ScenePrependHandleContent(fixture: old))
        defer { old.lazyRuntime.suspend(); first.close() }
        try await scenePrependReading(old, mount: first)
        let oldReceipt = try #require(handle.attachmentReceipt())
        let oldRequest = try #require(old.lazyRuntime.beginPage())
        #expect(old.lazyRuntime.hasExactDirectPage(oldRequest, armed: false))

        let next = try ScenePrependHandleFixture(handle: handle, kind: .eager)
        let second = Mount(ScenePrependHandleContent(fixture: next))
        defer { next.eager.suspend(); second.close() }
        try await scenePrependReading(next, mount: second)
        let newReceipt = try #require(handle.attachmentReceipt())
        #expect(newReceipt != oldReceipt && !handle.acceptsCurrent(oldReceipt))
        #expect(handle.acceptsCurrent(newReceipt))
        #expect(!old.lazyRuntime.hasExactDirectPage(oldRequest, armed: false))
        let nextRequest = try next.armEager()
        #expect(next.eager.hasOwnedLegacyRowLease)
        #expect(old.lazyRuntime.armWillPrepend(requestID: oldRequest))
        #expect(!old.lazyRuntime.hasExactDirectPage(oldRequest, armed: true))
        old.lazyRuntime.noteInteraction()
        old.lazyRuntime.finishPage(requestID: oldRequest, applied: false)
        #expect(next.eager.hasOwnedLegacyRowLease)
        next.eager.finishPage(requestID: nextRequest, applied: false)
    }

    private func scenePrependReading(_ fixture: ScenePrependHandleFixture, mount: Mount) async throws {
        // First establish the actual native reader and a mounted tail; the
        // explicit row request must be a later observed state change.
        _ = try await settled(mount, rowID: "a29") { reading in
            reading.rowVisible && fixture.handle.attachmentReceipt() != nil
        }
        let native = try #require(scrolls(in: mount.host).first)
        let mapping = try #require(ChatScrollPrependMapping(scrollView: native))
        fixture.requestedID = "u8"
        _ = try await settled(mount, rowID: "u8") { reading in
            guard let attachment = fixture.handle.attachmentReceipt(),
                  fixture.handle.acceptsCurrent(attachment, expectedMapping: mapping),
                  reading.rowVisible && reading.maxOffsetY - reading.offsetY >= 1 / reading.backingScale else { return false }
            if let eager = fixture.eagerPublication { return fixture.eager.geometry.published == eager }
            if let publication = fixture.lazyPublication {
                return fixture.lazyRuntime.registry.visibleAnchor(stamp: publication.stamp, ledger: fixture.ledger) != nil
            }
            return false
        }
    }
}
