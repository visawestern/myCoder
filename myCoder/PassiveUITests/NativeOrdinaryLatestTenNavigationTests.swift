import AppKit
import Combine
import Foundation
import Observation
import SQLite
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

/// The same normal resident MessageRow and action scope mounted by the
/// ordinary production feed; the extra native marker supplies test geometry.
@MainActor
fileprivate struct LatestTenResidentLeaf: SwiftUI.View, Equatable {
    let message: Message
    let sessionID: String
    let root: String
    let pairIndex: Int?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message.id.utf8.elementsEqual(rhs.message.id.utf8)
            && lhs.message.content == rhs.message.content && lhs.pairIndex == rhs.pairIndex
            && lhs.sessionID.utf8.elementsEqual(rhs.sessionID.utf8)
    }

    var body: some SwiftUI.View {
        MessageRow(message: message, projectRoot: root, sessionID: sessionID, pairIndex: pairIndex, theme: .dark)
            .background {
                NativePassiveEagerRevealControllerTests.Marker(id: message.id)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

@MainActor
@Observable
final class LatestTenNativeFixture {
    let database: DatabaseManager
    let bridge: DatabaseBridge
    let store: MessageStore
    let source: PassiveVisualHistorySource
    let owner: ChatTurnDisplayPolicy.Owner
    let scope: PassiveOrdinaryPrependRuntime.Geometry.Scope
    let capture: PassiveChatDisplayCapture
    let runtime: PassiveLazyPrependRuntime
    let ledger: PassiveChatRemountLedger
    let expected: [String]
    let useWitness: Bool
    var feed: ChatFeedSnapshot
    var publication: PassiveLazyPrependRuntime.Publication
    @ObservationIgnored var sourceRevision = UUID()
    @ObservationIgnored var witness: PassiveOrdinaryLatestTenNavigation.Witness?
    @ObservationIgnored var proxyCount = 0
    @ObservationIgnored var stockHookCount = 0
    @ObservationIgnored var subscription: AnyCancellable?

    init(lastReplies: Int = 80, useWitness: Bool = false) throws {
        self.useWitness = useWitness
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ordinary-latest-ten-\(UUID())")
        let chat = "ordinary-latest-ten"
        try db.insertProject(id: "fixture", name: "Synthetic", path: root.path)
        try db.insertSession(id: chat, projectId: "fixture", title: "Saved", directory: root.path)
        try db.insertMessage(id: "earlier", sessionId: chat, role: "assistant", content: "Earlier unanchored saved text")
        var groups: [[String]] = []
        for index in 0..<13 {
            let request = "u\(index)"
            try db.insertMessage(id: request, sessionId: chat, role: "user", content: "Saved question \(index)")
            var ids = [request]
            let replies = index == 12 ? lastReplies : (index == 10 ? 0 : 2)
            for reply in 0..<replies {
                let id = "\(request)-a\(reply)"
                let stopped = index == 9 && reply == 1
                let unfinished = index == 12 && reply == lastReplies - 1
                try db.insertMessage(id: id, sessionId: chat, role: "assistant",
                    content: index == 8 && reply == 1 ? "Synthetic failure" : "Saved answer \(reply)",
                    metadata: stopped ? "{\"wasInterrupted\":true}" : nil, isFinished: !unfinished)
                ids.append(id)
            }
            groups.append(ids)
        }
        try sql.execute("UPDATE messages SET created_at = rowid")
        self.expected = Array(groups.suffix(10).joined())
        self.database = db
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        self.bridge = bridge
        try sql.execute("PRAGMA query_only = ON")
        let writer = StreamingMessageWriter(write: { _, _ in Issue.record("Unexpected synthetic writer") })
        let store = MessageStore(streamingWriter: writer, bridge: bridge,
            initialRenderAppearance: (Color(red: 0, green: 0, blue: 0), false))
        try loadSyntheticLatestTenHistory(store: store, db: db, sessionID: chat,
            unfinishedID: "u12-a\(lastReplies - 1)")
        store.loadedSessionID = chat
        store.isPinnedToBottom = false
        self.store = store
        let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: chat, displayGeneration: UUID())
        self.owner = owner
        self.source = PassiveVisualHistorySource(sceneID: owner.windowID, bridge: bridge)
        let scope = PassiveOrdinaryPrependRuntime.Geometry.Scope(owner: owner, projectRoot: root.path,
                                                                 hydrationVisitID: store.partsHydrationVisitID)
        self.scope = scope
        self.capture = .init(chatID: chat, projectRoot: root.path)
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        let raw = store.messages, feed = ChatFeedRenderLogic.snapshot(from: raw)
        self.runtime = runtime
        self.ledger = ledger
        self.feed = feed
        let revision = UUID()
        self.sourceRevision = revision
        let initial = runtime.stageBody(scope: scope, sourceRevision: revision,
            rawIDs: raw.map(\.id), displayedIDs: feed.messages.map(\.id), ledger: ledger)
        self.publication = try #require(initial)
        store.onWillPrependOlder = { [weak self] in self?.stockHookCount += 1 }
        subscription = store.objectWillChange.sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let previous = self.sourceRevision
                self.sourceRevision = UUID()
                self.runtime.sourceChanged(baseScope: self.scope, previousRevision: previous, revision: self.sourceRevision)
            }
        }
    }

    var remountScope: PassiveChatRemountLedger.Scope? {
        .init(sceneID: owner.windowID, chatID: owner.chatID, projectRoot: scope.projectRoot)
    }

    func navigationCapture() throws -> PassiveOrdinaryLatestTenNavigation.Capture {
        let start = try #require(store.visibleWindowStart)
        let scope = PassiveVisualHistoryScope(owner: owner, projectRoot: self.scope.projectRoot,
            sessionDirectory: self.scope.projectRoot, hydrationVisitID: store.partsHydrationVisitID, sourceRevision: sourceRevision)
        return .init(source: source, scope: scope, bridge: bridge,
                     rawKeys: PassiveVisualHistorySource.residentKeys(store.messages),
                     windowStart: start, nativeStamp: publication.stamp,
                     witness: useWitness ? witness : nil)
    }

    func prepare(_ current: PassiveOrdinaryLatestTenNavigation.Capture,
                 replacingKeys: [PassiveVisualHistoryResidentKey]? = nil,
                 recover: Bool = false) async -> PassiveOrdinaryLatestTenNavigation.Plan? {
        let source = current.source, scope = current.scope, keys = replacingKeys ?? current.rawKeys, start = current.windowStart
        let witness = current.witness
        return await Task.detached {
            PassiveOrdinaryLatestTenNavigation.prepare(source: source, scope: scope, rawKeys: keys,
                start: start, witness: witness, recover: recover)
        }.value
    }

    func writeUnrelatedEpochChange() throws {
        let sql = try #require(database.db)
        // This is the private in-memory fixture only. The other saved chat
        // changes the conservative write epoch without changing this tail.
        try sql.execute("PRAGMA query_only = OFF")
        try database.insertSession(id: "other-chat", projectId: "fixture", title: "Other", directory: scope.projectRoot)
        try database.insertMessage(id: "other-row", sessionId: "other-chat", role: "user", content: "Other chat")
        try sql.execute("PRAGMA query_only = ON")
    }

    func apply(_ plan: PassiveOrdinaryLatestTenNavigation.Plan, capture: PassiveOrdinaryLatestTenNavigation.Capture,
               requestID: UUID, beforeAuthorization: @escaping @MainActor () -> Void = {}) async -> Bool {
        guard case let .preceding(receipt) = plan.navigation else { return false }
        var checked = false
        let result = await PassiveOrdinaryLatestTenNavigation.apply(plan, receipt: receipt, capture: capture,
            store: store, native: runtime, requestID: requestID, isCurrent: { [self] allowPaging in
                if allowPaging && !checked {
                    checked = true
                    beforeAuthorization()
                }
                return sourceRevision == capture.scope.sourceRevision
                    && store.partsHydrationVisitID == capture.scope.hydrationVisitID
                    && store.visibleWindowStart == capture.windowStart
                    && PassiveVisualHistorySource.residentKeys(store.messages) == capture.rawKeys
            })
        if result.applied {
            witness = result.witness
            publishAppliedFeed()
        }
        return result.applied
    }

    /// The same unchanged local lazy branch as ChatPanelView.loadOlderPage,
    /// after the verified latest-ten boundary. No remote or active selection.
    func applyStockPage(requestID: UUID) async -> Bool {
        let applied = await store.loadOlderFromDatabaseInBackground(sessionId: owner.chatID,
            pageSize: ChatWindowLogic.pageSize, beforeVisiblePrepend: { [self] in
                runtime.armWillPrepend(requestID: requestID)
            })
        runtime.finishPage(requestID: requestID, applied: applied)
        if applied { witness = nil; publishAppliedFeed() }
        return applied
    }

    private func publishAppliedFeed() {
        let raw = store.messages
        let next = ChatFeedRenderLogic.snapshot(from: raw)
        if let staged = runtime.stageBody(scope: scope, sourceRevision: sourceRevision, rawIDs: raw.map(\.id),
                                           displayedIDs: next.messages.map(\.id), ledger: ledger) {
            publication = staged
        }
        feed = next
    }
}

@MainActor
struct LatestTenNativeContent: SwiftUI.View {
    let fixture: LatestTenNativeFixture
    @State private var viewportHeight = NativePassiveEagerRevealControllerTests.viewportHeight

    var body: some SwiftUI.View {
        let publication = fixture.publication, feed = fixture.feed
        ScrollViewReader { proxy in
            ScrollView {
                PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                    capture: fixture.capture, boundOwner: nil, loadingIndicator: { EmptyView() }, rows: {
                        PassiveChatFeedSurface.makeRows(feed: feed, frameStamp: nil,
                            lazyPrepend: (registry: fixture.runtime.registry, stamp: publication.stamp),
                            confirmedChatID: { fixture.capture.chatID }, separator: { _ in Color.clear.frame(height: 1) },
                            row: { message, pair in
                                LatestTenResidentLeaf(message: message, sessionID: fixture.owner.chatID,
                                    root: fixture.scope.projectRoot, pairIndex: pair)
                            })
                        Color.clear.frame(height: 1).id(ChatScrollLogic.bottomAnchorID)
                    })
                    .background(PassiveChatRemountMarker(ledger: fixture.ledger, scope: fixture.remountScope)
                        .allowsHitTesting(false).accessibilityHidden(true))
            }
            .chatScrollSpaceReporter()
            .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                onUserScroll: { fixture.runtime.noteInteraction(expectedScope: publication.scope) }))
            .environment(\.passiveTextPoolOwnerID, fixture.owner.windowID)
            .environment(\.chatExportWindowID, fixture.owner.windowID)
            .onChange(of: publication.stamp) { _, _ in
                fixture.runtime.issueProxy(for: publication, proxy: { id, anchor in
                    fixture.proxyCount += 1
                    proxy.scrollTo(id, anchor: anchor)
                })
            }
        }
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Actual normal local latest-ten navigation materializes full resident MessageRows 60→100→106 with native anchor")
    func nativeOrdinaryLatestTenNavigation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try LatestTenNativeFixture()
        let mount = Mount(LatestTenNativeContent(fixture: fixture))
        let stock = ChatScrollBridge.shared
        stock.detach()
        defer { fixture.subscription?.cancel(); fixture.runtime.suspend(); stock.detach(); mount.close() }
        let raw = fixture.store.messages
        try #require(raw.count == 60 && fixture.expected.count == 106)
        _ = try await settled(mount, rowID: "u12-a79") { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let document = try #require(scroll.documentView)
        stock.attach(from: document)
        try await performLatestTenPage(fixture, mount: mount, scroll: scroll, expectedCount: 100, denyFirst: true)
        try await performLatestTenPage(fixture, mount: mount, scroll: scroll, expectedCount: 106, denyFirst: false)
        #expect(fixture.store.messages.map(\.id) == fixture.expected)
        #expect(fixture.store.messages.filter { $0.role == .user }.count == 10)
        #expect(fixture.store.messages.first?.id == "u3")
        let retained = Array(fixture.store.messages.suffix(raw.count))
        #expect(retained.map(\.id) == raw.map(\.id))
        #expect(retained.map { MessageEditLogic.canEdit($0) } == raw.map { MessageEditLogic.canEdit($0) })
        #expect(retained.map { MessageEditLogic.canResend($0) } == raw.map { MessageEditLogic.canResend($0) })
        let capture = try fixture.navigationCapture()
        let prepared = await fixture.prepare(capture)
        let plan = try #require(prepared)
        guard case .complete(let first) = plan.navigation else {
            Issue.record("Latest-ten boundary must now be resident")
            return
        }
        #expect(first == 0 && fixture.stockHookCount == 0 && fixture.proxyCount == 2)
        #expect(stock.prependAnchor == nil && stock.prependRowAnchor == nil)
        #expect(fixture.database.isInMemory && scrolls(in: mount.host).first === scroll)
    }

    @Test("A stale long-page wheel cannot recover on its old motion or first settle")
    func ordinaryLatestTenRecoveryInputEdges() {
        var wheel = OrdinaryLatestTenRecoveryInput(failedWheel: true)
        #expect(!wheel.permitsWheel(phase: .changed, momentum: []))
        #expect(!wheel.permitsWheel(phase: [], momentum: .changed))
        #expect(wheel.permitsWheel(phase: .began, momentum: []))
        #expect(wheel.permitsWheel(phase: [], momentum: []))
        let firstWheelSettle = wheel.permitsSettled()
        let nextWheelSettle = wheel.permitsSettled()
        #expect(!firstWheelSettle)
        #expect(nextWheelSettle)
        var settled = OrdinaryLatestTenRecoveryInput(failedWheel: false)
        let nextSettled = settled.permitsSettled()
        #expect(nextSettled)
    }

    @Test("Ordinary native continuation recovers a stale epoch and restores 60→100→140→180→206")
    func nativeOrdinaryLatestTenLongContinuation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try LatestTenNativeFixture(lastReplies: 180, useWitness: true)
        let mount = Mount(LatestTenNativeContent(fixture: fixture))
        let stock = ChatScrollBridge.shared
        stock.detach()
        defer { fixture.subscription?.cancel(); fixture.runtime.suspend(); stock.detach(); mount.close() }
        let raw = fixture.store.messages
        try #require(raw.count == 60 && fixture.expected.count == 206)
        _ = try await settled(mount, rowID: "u12-a179") { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let document = try #require(scroll.documentView)
        stock.attach(from: document)
        try await performLatestTenPage(fixture, mount: mount, scroll: scroll, expectedCount: 100, denyFirst: false)
        try await performLatestTenPage(fixture, mount: mount, scroll: scroll, expectedCount: 140, denyFirst: false)
        let current = try fixture.navigationCapture()
        try #require(current.witness != nil)
        var wrongKeys = current.rawKeys
        let middle = wrongKeys.count / 2
        wrongKeys[middle] = .init(id: "synthetic-wrong-middle", role: wrongKeys[middle].role)
        let wrongPlan = await fixture.prepare(current, replacingKeys: wrongKeys)
        #expect(wrongPlan == nil)
        #expect(fixture.store.messages.map(\.id) == current.rawKeys.map(\.id))
        #expect(fixture.proxyCount == 2 && fixture.stockHookCount == 0)
        try fixture.writeUnrelatedEpochChange()
        let stalePlan = await fixture.prepare(current)
        #expect(stalePlan == nil)
        #expect(fixture.store.messages.map(\.id) == current.rawKeys.map(\.id))
        // A separate actual local movement can now recover that unchanged
        // persisted tail, but the one-pixel veto still applies beyond 130.
        try await performLatestTenPage(fixture, mount: mount, scroll: scroll,
            expectedCount: 180, denyFirst: true, recover: true)
        try await performLatestTenPage(fixture, mount: mount, scroll: scroll, expectedCount: 206, denyFirst: false)
        #expect(fixture.store.messages.map(\.id) == fixture.expected)
        #expect(fixture.store.messages.filter { $0.role == .user }.count == 10)
        #expect(fixture.store.messages.first?.id == "u3")
        let retained = Array(fixture.store.messages.suffix(raw.count))
        #expect(retained.map(\.id) == raw.map(\.id))
        #expect(retained.map { MessageEditLogic.canEdit($0) } == raw.map { MessageEditLogic.canEdit($0) })
        #expect(retained.map { MessageEditLogic.canResend($0) } == raw.map { MessageEditLogic.canResend($0) })
        let final = try fixture.navigationCapture()
        let prepared = await fixture.prepare(final)
        let plan = try #require(prepared)
        guard case .complete(let first) = plan.navigation else {
            Issue.record("Greater-than-130 latest-ten boundary must be fully resident")
            return
        }
        #expect(first == 0 && fixture.proxyCount == 4 && fixture.stockHookCount == 0)
        #expect(stock.prependAnchor == nil && stock.prependRowAnchor == nil)
        #expect(fixture.database.isInMemory && scrolls(in: mount.host).first === scroll)
    }

    func performLatestTenPage(_ fixture: LatestTenNativeFixture, mount: Mount, scroll: NSScrollView,
                              expectedCount: Int, denyFirst: Bool, recover: Bool = false,
                              priorVisibleID: String? = nil) async throws {
        let old = try await latestTenReadingAnchor(fixture, mount: mount, scroll: scroll)
        if denyFirst {
            try checkLatestTenOwnedWheel(fixture, mount: mount, scroll: scroll)
            let raw = fixture.store.messages.map(\.id)
            let priorProxies = fixture.proxyCount
            let capture = try fixture.navigationCapture()
            let request = try #require(fixture.runtime.beginPage())
            let prepared = await fixture.prepare(capture, recover: recover)
            let plan = try #require(prepared)
            let denied = await fixture.apply(plan, capture: capture, requestID: request) {
                do { try self.move(scroll, from: old.offsetY, to: old.offsetY + 1 / old.scale) }
                catch { Issue.record("Synthetic native one-pixel input failed: \(error)") }
            }
            #expect(!denied && fixture.store.messages.map(\.id) == raw)
            #expect(fixture.proxyCount == priorProxies && fixture.stockHookCount == 0)
            let moved = try #require(fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger))
            #expect(abs(moved.offsetY - old.offsetY - 1 / old.scale) < 0.01)
        }
        let anchor = try await latestTenReadingAnchor(fixture, mount: mount, scroll: scroll)
        if let priorVisibleID { try #require(anchor.rowID == priorVisibleID) }
        let capture = try fixture.navigationCapture()
        let request = try #require(fixture.runtime.beginPage())
        let prepared = await fixture.prepare(capture, recover: recover)
        let plan = try #require(prepared)
        let beforeProxy = fixture.proxyCount
        let applied = await fixture.apply(plan, capture: capture, requestID: request)
        try #require(applied && fixture.store.messages.count == expectedCount)
        do {
            let restored = try await settled(mount, rowID: anchor.rowID) {
                $0.rowVisible && abs($0.rowTopInViewport - anchor.viewportY) < 1 / anchor.scale
            }
            #expect(abs(restored.rowTopInViewport - anchor.viewportY) < 1 / anchor.scale)
        } catch {
            let live = fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger)
            print("P01 ordinary latest-ten native anchor=\(anchor.rowID) expectedRows=\(expectedCount) live=\(live?.rowID ?? "nil") proxies=\(fixture.proxyCount) clip=\(scroll.contentView.bounds)")
            throw error
        }
        #expect(fixture.proxyCount == beforeProxy + 1 && fixture.stockHookCount == 0)
    }

    private func checkLatestTenOwnedWheel(_ fixture: LatestTenNativeFixture, mount: Mount,
                                          scroll: NSScrollView) throws {
        let stamp = fixture.publication.stamp
        let clip = scroll.contentView
        let point = clip.convert(NSPoint(x: clip.bounds.midX, y: clip.bounds.midY), to: nil)
        let same = fixture.runtime.registry.wheelSample(window: mount.window, location: point,
                                                        stamp: stamp, ledger: fixture.ledger)
        #expect(same != nil)
        let noRows = PassiveLazyRowRegistry()
        noRows.enter(stamp: stamp)
        #expect(noRows.ownsWheel(window: mount.window, location: point, stamp: stamp, ledger: fixture.ledger))
        #expect(noRows.wheelSample(window: mount.window, location: point, stamp: stamp, ledger: fixture.ledger) == nil)
        let foreign = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        foreign.isReleasedWhenClosed = false
        defer { foreign.close() }
        #expect(!noRows.ownsWheel(window: foreign, location: point, stamp: stamp, ledger: fixture.ledger))
        #expect(fixture.runtime.registry.wheelSample(window: foreign, location: point,
                                                      stamp: stamp, ledger: fixture.ledger) == nil)
        let outside = clip.convert(NSPoint(x: clip.bounds.maxX + 10, y: clip.bounds.midY), to: nil)
        #expect(fixture.runtime.registry.wheelSample(window: mount.window, location: outside,
                                                      stamp: stamp, ledger: fixture.ledger) == nil)
    }

    func latestTenReadingAnchor(_ fixture: LatestTenNativeFixture, mount: Mount,
                                        scroll: NSScrollView) async throws -> PassiveLazyNativeRowSample {
        let current = fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger)
        let offset = try #require(current?.offsetY)
        // Deliberate ordinary native user movement near the top. Use the real
        // currently materialized anchor, never an estimated arbitrary target.
        let target = min(offset, scroll.contentView.bounds.height / 2)
        try move(scroll, from: offset, to: target)
        let deadline = ContinuousClock.now + .seconds(5)
        var prior: PassiveLazyNativeRowSample?
        while ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            if let row = fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger),
               !row.isAtPhysicalBottom, row.offsetY < row.viewportHeight * ChatWindowLogic.prefetchScreens {
                if prior == row { return row }
                prior = row
            } else {
                prior = nil
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw CocoaError(.coderInvalidValue)
    }
}
