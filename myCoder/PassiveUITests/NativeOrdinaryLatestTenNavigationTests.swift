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

/// Test-only composition: one ordinary native scroll document, one untouched
/// canonical tail, plus exact separately owned read-only saved prefix rows.
@MainActor @Observable
fileprivate final class LatestTenMixedVisualPrefix {
    let scope: PassiveVisualHistoryScope
    var rows: [PassiveVisualHistoryRow] = []
    var requestedCanonicalID: String?
    @ObservationIgnored var explicitFixtureSeekCount = 0

    init(scope: PassiveVisualHistoryScope) { self.scope = scope }
}

@MainActor
fileprivate struct LatestTenMixedNativeContent: SwiftUI.View {
    let fixture: LatestTenNativeFixture
    let prefix: LatestTenMixedVisualPrefix
    @State private var viewportHeight = NativePassiveEagerRevealControllerTests.viewportHeight

    var body: some SwiftUI.View {
        let publication = fixture.publication, feed = fixture.feed
        ScrollViewReader { proxy in
            ScrollView {
                PassiveChatFeedSurface.makeStack(usesEagerStack: false, viewportHeight: viewportHeight,
                    capture: fixture.capture, boundOwner: nil, loadingIndicator: { EmptyView() }, rows: {
                        PassiveVisualHistoryRows.make(rows: prefix.rows, scope: prefix.scope, language: .english)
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
            .onChange(of: prefix.requestedCanonicalID) { _, id in
                if let id {
                    prefix.explicitFixtureSeekCount += 1
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
        }
    }
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("One native scroll shows an exact read-only saved prefix and the ordinary latest-ten tail without canonical loading")
    func nativeMixedReadOnlyLatestTenPrefix() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try LatestTenNativeFixture()
        let raw = fixture.store.messages
        let rawIDs = raw.map(\.id)
        let capture = try fixture.navigationCapture()
        let opening = try #require(try capture.source.open(scope: capture.scope))
        try #require(raw.count == 60 && fixture.expected.count == 106 && opening.interval.rowCount == 106)
        let prefix = LatestTenMixedVisualPrefix(scope: capture.scope)
        // Only the logical interval is open before the first real resident mount.
        #expect(prefix.rows.isEmpty)
        let mount = Mount(LatestTenMixedNativeContent(fixture: fixture, prefix: prefix))
        let stock = ChatScrollBridge.shared
        stock.detach()
        defer { fixture.subscription?.cancel(); fixture.runtime.suspend(); stock.detach(); mount.close() }
        let tailID = try #require(rawIDs.last)
        _ = try await settled(mount, rowID: tailID) { geometry in
            guard geometry.rowVisible, let lease = fixture.ledger.activeLease,
                  let native = fixture.ledger.currentLazyNativeScroll(lease: lease) else { return false }
            return native.window === mount.window && native.documentView?.window === mount.window
        }
        let scroll = try #require(scrolls(in: mount.host).first)
        let document = try #require(scroll.documentView)
        let lease = try #require(fixture.ledger.activeLease)
        let revision = fixture.sourceRevision
        try #require(revision == capture.scope.sourceRevision)
        try #require(scrolls(in: mount.host).count == 1
            && document.window === mount.window
            && fixture.ledger.currentLazyNativeScroll(lease: lease) === scroll)

        // Explicit fixture inspection obtains the actual adjacent prefix, not
        // the duplicate latest page and not an ordinary MessageStore prepend.
        let adjacent = try #require(try capture.source.readAdjacentPrefix(opening: opening,
            currentScope: capture.scope, residentSuffix: capture.rawKeys, residentWindowStart: capture.windowStart))
        #expect(adjacent.receipt.rowCount == 40)
        #expect(adjacent.page.rows.map(\.index) == Array(6..<46))
        try #require(try capture.source.isCurrent(opening: opening, currentScope: capture.scope))
        prefix.rows = adjacent.page.rows
        let firstAdjacent = try #require(prefix.rows.first)
        try await inspectMixedPrefixTop(firstAdjacent, scope: capture.scope, fixture: fixture, mount: mount,
                                       scroll: scroll, document: document, lease: lease)

        // Only after visiting that prefix, use its issued predecessor cursor.
        let olderCursor = try #require(adjacent.page.olderCursor)
        let oldest = try #require(try capture.source.readPage(opening: opening, currentScope: capture.scope,
            direction: .older, cursor: olderCursor, rowLimit: 40))
        #expect(oldest.rows.map(\.index) == Array(0..<6) && oldest.olderCursor == nil)
        try #require(try capture.source.isCurrent(opening: opening, currentScope: capture.scope))
        prefix.rows = oldest.rows + prefix.rows
        let first = try #require(prefix.rows.first)
        try await inspectMixedPrefixTop(first, scope: capture.scope, fixture: fixture, mount: mount,
                                       scroll: scroll, document: document, lease: lease)
        let prefixIDs = prefix.rows.map(\.messageID)
        #expect(prefix.rows.map(\.index) == Array(0..<46))
        #expect((prefixIDs + rawIDs).map { Data($0.utf8) } == fixture.expected.map { Data($0.utf8) })
        #expect(Set((prefixIDs + rawIDs).map { Data($0.utf8) }).count == 106)
        #expect(prefix.rows.filter { $0.role == .user }.map(\.messageID) == (3...12).map { "u\($0)" })
        #expect(prefix.rows.contains { $0.messageID == "u8-a1" && $0.visibleText == "Synthetic failure" })
        #expect(prefix.rows.contains { $0.messageID == "u9-a1" && $0.needsMaterialization })
        #expect(prefixIDs.contains("u10") && !prefixIDs.contains(where: { $0.hasPrefix("u10-a") }))
        #expect(raw.last?.id == tailID)
        // The visually mounted earlier identity has no ordinary native row authority.
        #expect(fixture.runtime.registry.sample(rowID: first.messageID,
            stamp: fixture.publication.stamp, ledger: fixture.ledger) == nil)

        // Visit the canonical tail again in the SAME document. This explicit
        // local fixture seek is not evidence of automatic anchor restoration.
        prefix.requestedCanonicalID = tailID
        _ = try await settled(mount, rowID: tailID) { $0.rowVisible }
        #expect(fixture.runtime.registry.sample(rowID: tailID,
            stamp: fixture.publication.stamp, ledger: fixture.ledger) != nil)
        #expect(prefix.explicitFixtureSeekCount == 1 && fixture.proxyCount == 0)
        try #require(scrolls(in: mount.host).count == 1 && scrolls(in: mount.host).first === scroll
            && scroll.documentView === document && document.window === mount.window
            && fixture.ledger.activeLease == lease
            && fixture.ledger.currentLazyNativeScroll(lease: lease) === scroll)
        let current = fixture.store.messages
        #expect(current.map(\.id) == rawIDs && current.map(\.content) == raw.map(\.content))
        #expect(current.map(\.role) == raw.map(\.role) && current.map(\.reasoning) == raw.map(\.reasoning))
        #expect(current.map(\.isFinished) == raw.map(\.isFinished)
            && current.map { $0.parts.map(\.id) } == raw.map { $0.parts.map(\.id) })
        #expect(fixture.publication.rawIDs == rawIDs && fixture.publication.displayedIDs == fixture.feed.messages.map(\.id))
        #expect(fixture.sourceRevision == revision && fixture.stockHookCount == 0 && !fixture.runtime.hasPendingPage)
        #expect(stock.prependAnchor == nil && stock.prependRowAnchor == nil)
        let sql = try #require(fixture.database.db)
        #expect(fixture.database.isInMemory && fixture.bridge.messageCount(sessionId: fixture.owner.chatID) == 116)
        let savedTail = try #require(try fixture.database.getMessageTail(sessionId: fixture.owner.chatID, take: 1).first)
        #expect(savedTail.id == tailID && !savedTail.isFinished)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        try #require(try capture.source.isCurrent(opening: opening, currentScope: capture.scope))
        print("P01 mixed read-only prefix=\(prefix.rows.count) canonical=\(current.count) logical=\(fixture.expected.count)")
    }

    /// Explicit test-only inspection within the actual same native document;
    /// no authority to restore a reader's anchor after production publication.
    private func inspectMixedPrefixTop(_ row: PassiveVisualHistoryRow, scope: PassiveVisualHistoryScope,
                                       fixture: LatestTenNativeFixture, mount: Mount,
                                       scroll: NSScrollView, document: NSView,
                                       lease: PassiveChatRemountLedger.Lease) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        let expected = PassiveVisualHistoryMountedRowIdentity(scope: scope, index: row.index,
                                                               messageID: Data(row.messageID.utf8))
        var consecutive = false
        while ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            // The original attachment must survive prefix publication even
            // while the lazy geometry settles. Never accept a replacement
            // document or the same scroll object under a new marker lease.
            try #require(scroll.documentView === document && document.window === mount.window
                && fixture.ledger.activeLease == lease)
            if fixture.ledger.currentLazyNativeScroll(lease: lease) === scroll,
               let viewport = fixture.ledger.currentLazyViewport(lease: lease) {
                if viewport.sample.offsetY >= 1 / viewport.sample.scale {
                    try move(scroll, from: viewport.sample.offsetY, to: 0)
                    consecutive = false
                } else {
                    let matches = mixedVisualMarkers(in: mount.host).filter { $0.identity == expected }
                    if matches.count == 1, let marker = matches.first,
                       marker.window === mount.window, marker.enclosingScrollView === scroll,
                       marker.isDescendant(of: document), !marker.isHiddenOrHasHiddenAncestor {
                        let clip = scroll.contentView
                        let overlap = marker.convert(marker.bounds, to: clip).intersection(clip.bounds)
                        if !overlap.isNull && overlap.width > 0 && overlap.height > 0 {
                            if consecutive {
                                try #require(scrolls(in: mount.host).count == 1
                                    && scrolls(in: mount.host).first === scroll
                                    && fixture.ledger.activeLease == lease)
                                return
                            }
                            consecutive = true
                        } else { consecutive = false }
                    } else { consecutive = false }
                }
            } else { consecutive = false }
            try await Task.sleep(for: .milliseconds(8))
        }
        throw CocoaError(.coderInvalidValue)
    }

    private func mixedVisualMarkers(in view: NSView) -> [NativePassiveVisualHistoryRowMarkerView] {
        let own = (view as? NativePassiveVisualHistoryRowMarkerView).map { [$0] } ?? []
        return own + view.subviews.flatMap { mixedVisualMarkers(in: $0) }
    }
}
