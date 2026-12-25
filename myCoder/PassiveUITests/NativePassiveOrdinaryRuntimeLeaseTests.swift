import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderUI

/// Actual production ordinary runtime, actual scoped stock bridge and native
/// synthetic row/extent packets. No AppState, SQLite, provider, profile or focus.
@MainActor
extension NativePassiveEagerRevealControllerTests {
    @MainActor @Observable
    fileprivate final class RuntimeLeaseFixture {
        typealias Runtime = PassiveOrdinaryPrependRuntime
        let baseScope: Runtime.Geometry.Scope
        let allRows: [Row]
        var rows: [Row]
        var publication: Runtime.Publication
        var requestedID: String?
        var lastGrowth: CGFloat = 0
        @ObservationIgnored let runtime: Runtime
        @ObservationIgnored let remount = PassiveChatRemountLedger()
        @ObservationIgnored var packets: [PassiveEagerAnchorFramePacket] = []

        init() throws {
            let owner = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture-runtime-lease",
                                                     displayGeneration: UUID())
            let base = Runtime.Geometry.Scope(owner: owner, projectRoot: "fixture-runtime-root",
                                               hydrationVisitID: UUID())
            let all = (0..<54).flatMap { i in
                [Row(id: "u\(i)", height: 28), Row(id: "a\(i)", height: i == 24 ? 380 : 36)]
            }
            let initial = Array(all.suffix(60)), runtime = Runtime()
            let first = try #require(runtime.stageBody(baseScope: base, sourceRevision: UUID(),
                rawIDs: initial.map(\.id), displayedIDs: initial.map(\.id)))
            self.runtime = runtime
            baseScope = base
            allRows = all
            rows = initial
            publication = first
        }

        var remountScope: PassiveChatRemountLedger.Scope? {
            .init(sceneID: baseScope.owner.windowID, chatID: baseScope.owner.chatID, projectRoot: baseScope.projectRoot)
        }

        func beginStockPage() throws -> UUID {
            let request = try #require(runtime.beginPage())
            // Match the ordinary ChatRowFrameKey stock subset: user rows and
            // latest row only. The assistant-only viewport needs local geometry.
            let frames = Dictionary(uniqueKeysWithValues: packets.filter {
                $0.kind == .row && ($0.rowID.hasPrefix("u") || $0.rowID == "a53")
            }.map { ($0.rowID, $0.rect) })
            try #require(runtime.armWillPrepend(rowFrames: frames))
            try #require(runtime.hasOwnedLegacyRowLease)
            return request
        }

        func publish(count: Int, request: UUID, dropping displayID: String? = nil, growth: CGFloat = 0,
                     interveningSourceChange: Bool = false) throws {
            var nextRevision = UUID()
            let raw = Array(allRows.suffix(count)), displayed = raw.filter { $0.id != displayID }
            runtime.sourceChanged(baseScope: baseScope, previousRevision: publication.stamp.layoutRevision,
                                  revision: nextRevision)
            if interveningSourceChange {
                let unrelated = UUID()
                runtime.sourceChanged(baseScope: baseScope, previousRevision: nextRevision, revision: unrelated)
                nextRevision = unrelated
            }
            runtime.finishPage(requestID: request, applied: true)
            let next = try #require(runtime.stageBody(baseScope: baseScope, sourceRevision: nextRevision,
                rawIDs: raw.map(\.id), displayedIDs: displayed.map(\.id)))
            rows = displayed
            lastGrowth += growth
            publication = next
        }
    }

    @Test("Actual ordinary runtime and stock lease preserve a native assistant anchor over 60→100→108")
    func ordinaryRuntimeOwnsResidualAfterLegacyCompensation() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let fixture = try RuntimeLeaseFixture()
        let mount = Mount(RuntimeLeaseContent(fixture: fixture))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.onScroll = nil
        bridge.lastUserScrollAt = nil
        defer { fixture.runtime.suspend(); bridge.detach(); mount.close() }
        var reading = try await runtimeLeaseReading(fixture, mount: mount)
        let pixel = 1 / reading.backingScale
        for count in [100, 108] {
            let request = try fixture.beginStockPage()
            #expect(bridge.prependRowAnchor == nil) // no stock assistant anchor available
            try fixture.publish(count: count, request: request, growth: 80)
            let final = try await settled(mount, rowID: "a24") {
                fixture.runtime.geometry.published == fixture.publication && !fixture.runtime.hasPendingPage
                    && fixture.runtime.lastResidualResult == .corrected && $0.rowVisible && abs($0.rowTopInViewport - reading.rowTopInViewport) < pixel
            }
            #expect(fixture.rows.count == count && Set(fixture.publication.rawIDs).count == count)
            // Only accepted same-owner residual retirement clears both anchors;
            // a mere expiry or legacy fallback alone is not the positive oracle.
            #expect(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil && !bridge.prependCompensated)
            #expect(!fixture.runtime.hasOwnedLegacyRowLease)
            #expect(final.maxOffsetY - final.offsetY >= pixel)
            reading = final
        }
    }

    @Test("Same-page local projection veto retains exact stock row fallback")
    func ordinaryRuntimeVetoKeepsOwnedLegacyFallback() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let fixture = try RuntimeLeaseFixture()
        let mount = Mount(RuntimeLeaseContent(fixture: fixture))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.onScroll = nil
        bridge.lastUserScrollAt = nil
        defer { fixture.runtime.suspend(); bridge.detach(); mount.close() }
        let reading = try await runtimeLeaseReading(fixture, mount: mount, assistantOnly: false)
        let request = try fixture.beginStockPage()
        #expect(bridge.prependRowAnchor?.id == "u24")
        // Real raw prepend plus changed display membership and unrelated tail
        // growth. Local prefix proof fails; the visible stock user row survives.
        try fixture.publish(count: 100, request: request, dropping: "a52", growth: 80)
        #expect(!fixture.runtime.hasPendingPage)
        #expect(fixture.runtime.hasOwnedLegacyRowLease && bridge.prependAnchor != nil)
        let final = try await settled(mount, rowID: "u24") {
            fixture.runtime.geometry.published == fixture.publication && $0.rowVisible
                && abs($0.rowTopInViewport - reading.rowTopInViewport) < 1 / $0.backingScale
        }
        #expect(fixture.publication.rawIDs.count == 100 && fixture.rows.count == 99)
        #expect(bridge.prependCompensated) // stock height/row fallback, not local success
        #expect(fixture.runtime.lastResidualResult == nil)
        #expect(final.maxOffsetY - final.offsetY >= 1 / final.backingScale)
    }

    @Test("One actual physical pixel plus production input hook retires only the owned legacy page")
    func ordinaryRuntimeInputCancelsOwnedLegacyLease() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let fixture = try RuntimeLeaseFixture()
        let mount = Mount(RuntimeLeaseContent(fixture: fixture))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.onScroll = nil
        bridge.lastUserScrollAt = nil
        defer { fixture.runtime.suspend(); bridge.detach(); mount.close() }
        let before = try await runtimeLeaseReading(fixture, mount: mount)
        let scroll = try #require(scrolls(in: mount.host).first)
        let pixel = 1 / before.backingScale
        let request = try fixture.beginStockPage()
        let currentScope = fixture.publication.scope
        let staleScope = PassiveOrdinaryPrependRuntime.Geometry.Scope(owner: currentScope.owner,
            projectRoot: currentScope.projectRoot, hydrationVisitID: UUID())
        fixture.runtime.noteInteraction(expectedScope: staleScope)
        #expect(fixture.runtime.hasPendingPage && fixture.runtime.hasOwnedLegacyRowLease)
        try move(scroll, from: before.offsetY, to: before.offsetY - pixel)
        // Real native movement, followed by the same production input hook.
        // No OS input injection or foreground user action is simulated.
        fixture.runtime.noteInteraction(expectedScope: currentScope)
        let moved = try await settled(mount, rowID: "a24") { abs($0.offsetY - (before.offsetY - pixel)) < pixel / 2 }
        #expect(abs(moved.offsetY - before.offsetY) >= pixel - 0.01)
        #expect(!fixture.runtime.hasPendingPage && !fixture.runtime.hasOwnedLegacyRowLease)
        #expect(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil)
        try fixture.publish(count: 100, request: request)
        _ = try await settled(mount, rowID: "a24") { _ in fixture.runtime.geometry.published == fixture.publication }
        #expect(fixture.rows.count == 100 && !fixture.runtime.hasPendingPage)
        #expect(fixture.runtime.lastResidualResult == nil)
        #expect(!bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification))
        #expect(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil)
    }

    @Test("A second unrelated source publication retires the old owned legacy page")
    func ordinaryRuntimeUnrelatedSourceRetiresLegacyLease() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let fixture = try RuntimeLeaseFixture()
        let mount = Mount(RuntimeLeaseContent(fixture: fixture))
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onGeometryChange = nil
        bridge.onScroll = nil
        bridge.lastUserScrollAt = nil
        defer { fixture.runtime.suspend(); bridge.detach(); mount.close() }
        _ = try await runtimeLeaseReading(fixture, mount: mount)
        let request = try fixture.beginStockPage()
        try fixture.publish(count: 100, request: request, interveningSourceChange: true)
        #expect(!fixture.runtime.hasPendingPage && !fixture.runtime.hasOwnedLegacyRowLease)
        #expect(bridge.prependAnchor == nil && bridge.prependRowAnchor == nil)
        _ = try await settled(mount, rowID: "a24") { _ in fixture.runtime.geometry.published == fixture.publication }
        #expect(fixture.rows.count == 100 && fixture.runtime.lastResidualResult == nil)
        #expect(!bridge.compensatePrependIfNeeded(NSView.frameDidChangeNotification))
    }

    private func runtimeLeaseReading(_ fixture: RuntimeLeaseFixture, mount: Mount,
                                     assistantOnly: Bool = true) async throws -> Geometry {
        _ = try await settled(mount, rowID: "a53") { $0.rowVisible && fixture.runtime.geometry.published == fixture.publication }
        let scroll = try #require(scrolls(in: mount.host).first)
        let document = try #require(scroll.documentView)
        ChatScrollBridge.shared.attach(from: document)
        let anchor = assistantOnly ? "a24" : "u24"
        fixture.requestedID = anchor
        let top = try await settled(mount, rowID: anchor) { $0.rowVisible && abs($0.rowTopInViewport) < 1 }
        if !assistantOnly { return top }
        let pixel = 1 / top.backingScale
        try move(scroll, from: top.offsetY, to: top.offsetY + ceil(40 / pixel) * pixel)
        return try await settled(mount, rowID: "a24") {
            $0.rowVisible && $0.rowTopInViewport < -30 && $0.offsetY < $0.maxOffsetY
        }
    }

    private struct RuntimeLeaseContent: View {
        let fixture: RuntimeLeaseFixture
        @State private var viewportHeight: CGFloat = NativePassiveEagerRevealControllerTests.viewportHeight

        var body: some View {
            let publication = fixture.publication
            let stamp = publication.stamp
            ScrollViewReader { proxy in
                ScrollView {
                    ChatFeedStackLayout.make(usesEagerStack: true, viewportHeight: viewportHeight,
                        loadingIndicator: { EmptyView() }, rows: {
                            ForEach(fixture.rows) { row in
                                Marker(id: row.id).frame(width: 240, height: row.height + (row.id == "a53" ? fixture.lastGrowth : 0))
                                    .id(row.id)
                                    .chatRowFrameReporter(id: row.id, isUser: row.id.hasPrefix("u"), passiveAnchorStamp: stamp)
                            }
                            Color.clear.frame(height: 1)
                        })
                        .background(PassiveChatRemountMarker(ledger: fixture.remount, scope: fixture.remountScope,
                            revealController: fixture.runtime.geometry.controller, revealOwner: stamp.owner)
                            .allowsHitTesting(false).accessibilityHidden(true))
                        .passiveEagerAnchorContentExtent(stamp: stamp)
                        .onPreferenceChange(PassiveEagerAnchorFrameKey.self) { packets in
                            guard fixture.publication == publication else { return }
                            fixture.packets = packets
                            fixture.runtime.scheduleFrames(packets, publication: publication)
                        }
                }
                .modifier(ChatScrollSystemSignals(viewportHeight: $viewportHeight,
                    onUserScroll: { fixture.runtime.noteInteraction(expectedScope: publication.scope) }))
                .onChange(of: fixture.requestedID) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .top) }
                }
            }
        }
    }
}
