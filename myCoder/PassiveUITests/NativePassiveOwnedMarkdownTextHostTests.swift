import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Actual native shell rebinds, with no positive idle/native proof manufactured.
/// These tests distinguish live membership from physical child ownership; a
/// genuine positive same-window idle acknowledgement is separately required
/// before the production retireAcknowledged method can remove a hidden child.
@MainActor @Observable
fileprivate final class OwnedTextHostFixture {
    struct Slot: Identifiable {
        let id: String
        let rowID: String
    }

    let runtime: PassiveLazyPrependRuntime
    let ledger: PassiveChatRemountLedger
    let scope: PassiveLazyPrependRuntime.Scope
    let sourceRevision: UUID
    let authority = PassiveLazyOwnedTextPublication()
    let pool: RenderedTextViewPool
    let lease: PassiveTextPoolSceneLease
    let scene: WorkspaceRenderedRowsPresentation
    let pair: RenderedMessageKey
    let rawIDs = ["new-first", "older", "new-second", "retained"]
    var slots = [Slot(id: "first", rowID: "older"), Slot(id: "second", rowID: "older"),
                 Slot(id: "retained", rowID: "retained")]
    var publication: PassiveLazyPrependRuntime.Publication

    init() throws {
        let p = RenderedTextViewPool(), l = p.createSceneLease()
        let owner = ChatTurnDisplayPolicy.Owner(windowID: l.ownerID, chatID: "synthetic-owned",
                                               displayGeneration: UUID())
        let base = PassiveLazyPrependRuntime.Scope(owner: owner, projectRoot: "/synthetic/owned-text",
                                                   hydrationVisitID: UUID())
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger(), revision = UUID()
        let raw = ["new-first", "older", "new-second", "retained"]
        let pub = try #require(runtime.stageBody(scope: base, sourceRevision: revision, rawIDs: raw,
                                                displayedIDs: ["older", "retained"], ledger: ledger))
        let cache = WorkspaceRenderedRowsPresentation(ownerID: l.ownerID)
        let pair = RenderedMessageKey(sessionID: owner.chatID, pairIndex: 0)
        for id in ["older", "retained"] {
            _ = cache.row(for: Message(id: id, role: .assistant, content: "Synthetic " + id),
                at: pair, projectRoot: base.projectRoot, imagePaths: ChatImagePathExtractionCache(resolve: { _, _ in nil }))
        }
        self.runtime = runtime
        self.ledger = ledger
        self.scope = base
        self.sourceRevision = revision
        pool = p
        lease = l
        scene = cache
        self.pair = pair
        publication = pub
        authority.record(pub)
    }

    func removeLogicalOlderWithoutNativeRetirement() throws {
        try publish(["retained"])
    }

    func rebindFirstToFreshRow() throws {
        try publish(["new-first", "older", "retained"])
        slots[0] = .init(id: "first", rowID: "new-first")
    }

    func rebindSecondToFreshRow() throws {
        try publish(["new-first", "new-second", "retained"])
        slots[1] = .init(id: "second", rowID: "new-second")
    }

    private func publish(_ ids: [String]) throws {
        let pub = try #require(runtime.stageBody(scope: scope, sourceRevision: sourceRevision, rawIDs: rawIDs,
                                                displayedIDs: ids, ledger: ledger))
        authority.record(pub)
        publication = pub
    }

    /// A fictional native renderer, with actual child lifecycle and scoped
    /// pool membership. No test creates a detached positive pool entry.
    func makeLeaf(slot: Slot, coordinator: FileOpenMenuCoordinator) -> PathClickTextView {
        let key = MarkdownAttributedStringBuilder.RenderKey(text: slot.id + ":" + slot.rowID,
            fontSize: 14, textColorRGBA: 0xFFFFFFFF, isLight: false, lightTheme: "GitHub Light",
            darkTheme: "GitHub Dark", codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
        let leaf = pool.dequeue(key: key, authorization: lease.returnAuthorization) ?? PathClickTextView()
        leaf.renderPool = pool
        leaf.renderPoolKey = key
        leaf.renderPoolOwnerID = scope.owner.windowID
        leaf.renderPoolReturnAuthorization = lease.returnAuthorization
        leaf.renderPoolRowReceipt = .init(display: scope.owner, messageID: slot.rowID)
        leaf.menuCoordinator = coordinator
        leaf.isEditable = false
        leaf.beginPoolMount()
        updateLeaf(leaf, slot: slot)
        return leaf
    }

    func updateLeaf(_ leaf: PathClickTextView, slot: Slot) { leaf.string = slot.id + ":" + slot.rowID }
}

@MainActor
private struct OwnedTextHostContent: View {
    let fixture: OwnedTextHostFixture

    var body: some View {
        let rows = fixture.slots, publication = fixture.publication
        VStack(spacing: 0) {
            ForEach(rows) { slot in
                PassiveOwnedMarkdownTextRepresentable(visit: fixture.authority.offer(stamp: publication.stamp,
                    rowID: slot.rowID), receipt: .init(display: fixture.scope.owner, messageID: slot.rowID),
                    makeLeaf: { fixture.makeLeaf(slot: slot, coordinator: $0) },
                    updateLeaf: { leaf, _ in fixture.updateLeaf(leaf, slot: slot) },
                    measureLeaf: { _, _ in CGSize(width: 240, height: 42) },
                    makeMenuCoordinator: { FileOpenMenuCoordinator() })
                    .frame(width: 240, height: 42)
                    .id(slot.id)
            }
        }
        .frame(width: 260, height: 160)
    }
}

@MainActor
@Suite("Optional actual owned markdown child shell", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_FEED_STACK"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativePassiveOwnedMarkdownTextHostTests {
    @MainActor
    private final class Witness {
        weak var firstHost: PassiveOwnedMarkdownTextHost?
        weak var secondHost: PassiveOwnedMarkdownTextHost?
        weak var retainedHost: PassiveOwnedMarkdownTextHost?
        weak var firstOld: PathClickTextView?
        weak var secondOld: PathClickTextView?
        weak var retained: PathClickTextView?
        var returned = 0
        var derived = 0

        var initialNativeChildren: Bool {
            firstOld?.superview === firstHost && firstOld?.window != nil
                && secondOld?.superview === secondHost && secondOld?.window != nil
                && retained?.superview === retainedHost && retained?.window != nil
        }
        var stableHosts: Bool { firstHost?.window != nil && secondHost?.window != nil && retainedHost?.window != nil }

        func receive(_ receipt: PassiveTextPoolRowReceipt, fixture: OwnedTextHostFixture) {
            let authorization = fixture.lease.returnAuthorization
            let result = fixture.pool.releaseDetachedRows(display: fixture.scope.owner,
                authorizedMessageIDs: [receipt.messageID], returnedAtOrBefore: ContinuousClock.now,
                authorization: authorization, requireMatchingSceneLease: true, requireRepresentableReturn: true)
            returned += result.releasedViewCount
            derived += fixture.scene.releaseDetachedRows(result, expectedOwner: fixture.scope.owner,
                pool: fixture.pool, authorization: authorization, requireNoLiveTextSibling: true)
        }
    }

    @Test("Stable actual shells deny stale membership, rebind owned children and protect a live same-ID fragment")
    func actualOwnedChildRebind() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try OwnedTextHostFixture(), mount = Mount(OwnedTextHostContent(fixture: fixture))
        defer { mount.close() }
        let witness = Witness()
        try await settle(mount, phase: "initial actual private children") { captureInitial(mount, witness: witness) }
        let oldStamp = fixture.publication.stamp
        let receipt = PassiveTextPoolRowReceipt(display: fixture.scope.owner, messageID: "older")
        #expect(fixture.pool.liveFragments.hasLiveSibling(receipt))
        try fixture.removeLogicalOlderWithoutNativeRetirement()
        let stale = fixture.authority.offer(stamp: oldStamp, rowID: "older")
        #expect(!stale.admitsCurrentRow)
        // Mere logical exclusion cannot force idle removal of any native leaf.
        try await Task.sleep(for: .milliseconds(50))
        #expect(witness.initialNativeChildren && fixture.pool.occupancy(receipt: receipt) == 0)

        let authorization = fixture.lease.returnAuthorization
        let observation = try #require(fixture.pool.observeScopedDetachedReturns(display: fixture.scope.owner,
            authorizedMessageIDs: ["older"], authorization: authorization, expiresAt: ContinuousClock.now + .seconds(4),
            onReturn: { witness.receive($0, fixture: fixture) }))
        defer { fixture.pool.cancelScopedDetachedReturns(ownerID: fixture.scope.owner.windowID, observationID: observation) }

        // Normal genuine fresh-row rebind of the stable outer shell, not an
        // idle permit or fake SwiftUI dismantle. The shell owns its child.
        try fixture.rebindFirstToFreshRow()
        try await settle(mount, phase: "first real owned child replacement") {
            witness.returned == 1 && witness.firstHost?.child?.renderPoolRowReceipt?.messageID == "new-first"
                && witness.secondHost?.child?.renderPoolRowReceipt?.messageID == "older"
        }
        #expect(witness.stableHosts && witness.retained?.window != nil && witness.derived == 0)
        #expect(fixture.pool.liveFragments.hasLiveSibling(receipt))
        try fixture.rebindSecondToFreshRow()
        try await settle(mount, phase: "second real owned child replacement") {
            witness.returned == 2 && witness.derived == 1 && witness.firstOld == nil && witness.secondOld == nil
                && witness.secondHost?.child?.renderPoolRowReceipt?.messageID == "new-second"
        }
        #expect(witness.stableHosts && witness.retained?.window != nil)
        #expect(!fixture.pool.liveFragments.hasLiveSibling(receipt))
        #expect(fixture.scene.store.record(for: fixture.pair)?.rows[RenderedCacheID("older")] == nil)
        #expect(fixture.scene.store.record(for: fixture.pair)?.rows[RenderedCacheID("retained")] != nil)
        #expect(fixture.pool.occupancy(receipt: receipt) == 0)
    }

    @Test("A manually enqueued native view never grants idle authority, even with exact row and lease")
    func noSyntheticReturnAuthority() async throws {
        let fixture = try OwnedTextHostFixture()
        let pool = fixture.pool, owner = fixture.scope.owner
        let receipt = PassiveTextPoolRowReceipt(display: owner, messageID: "older")
        let authorization = fixture.lease.returnAuthorization
        let witness = Witness()
        #expect(pool.observeScopedDetachedReturns(display: owner, authorizedMessageIDs: ["older"],
            authorization: authorization, expiresAt: ContinuousClock.now,
            onReturn: { witness.receive($0, fixture: fixture) }) == nil)
        let observation = try #require(pool.observeScopedDetachedReturns(display: owner, authorizedMessageIDs: ["older"],
            authorization: authorization, expiresAt: ContinuousClock.now + .seconds(2),
            onReturn: { witness.receive($0, fixture: fixture) }))
        defer { pool.cancelScopedDetachedReturns(ownerID: owner.windowID, observationID: observation) }
        let key = MarkdownAttributedStringBuilder.RenderKey(text: "manual negative control",
            fontSize: 14, textColorRGBA: 0xFFFFFFFF, isLight: false, lightTheme: "GitHub Light",
            darkTheme: "GitHub Dark", codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
        pool.enqueue(PathClickTextView(), key: key, authorization: authorization, rowReceipt: receipt)
        pool.enqueue(PathClickTextView(), key: key, owner: owner.windowID, rowReceipt: receipt)
        await Task.yield()
        let rejected = pool.releaseDetachedRows(display: owner, authorizedMessageIDs: ["older"],
            returnedAtOrBefore: ContinuousClock.now, authorization: authorization,
            requireMatchingSceneLease: true, requireRepresentableReturn: true)
        #expect(rejected.releasedViewCount == 0 && rejected.scopedRows.isEmpty)
        #expect(witness.returned == 0 && witness.derived == 0 && pool.occupancy(receipt: receipt) == 2)
        #expect(fixture.scene.store.record(for: fixture.pair)?.rows[RenderedCacheID("older")] != nil)
    }

    private func captureInitial(_ mount: Mount, witness: Witness) -> Bool {
        autoreleasepool {
            for host in shells(in: mount.host) {
                guard let child = host.child else { continue }
                switch child.string {
                case "first:older": witness.firstHost = host; witness.firstOld = child
                case "second:older": witness.secondHost = host; witness.secondOld = child
                case "retained:retained": witness.retainedHost = host; witness.retained = child
                default: break
                }
            }
            return witness.initialNativeChildren
        }
    }

    private func shells(in view: NSView) -> [PassiveOwnedMarkdownTextHost] {
        if let host = view as? PassiveOwnedMarkdownTextHost { return [host] }
        return view.subviews.flatMap { shells(in: $0) }
    }

    private func settle(_ mount: Mount, phase: String, until observed: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !observed(), ContinuousClock.now < deadline {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(8))
        }
        if !observed() {
            print("owned-shell phase=\(phase) children=\(shells(in: mount.host).map { $0.child?.string ?? "nil" })")
        }
        try #require(observed(), "Actual owned shell phase did not complete")
    }

    private final class FixtureWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    @MainActor
    private final class Mount {
        let host: NSView
        let window: NSWindow

        init<V: View>(_ root: V) {
            let frame = NSRect(x: -20_000, y: -20_000, width: 260, height: 160)
            host = NSHostingView(rootView: root)
            host.frame = NSRect(origin: .zero, size: frame.size)
            window = FixtureWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.contentView = host
            window.setFrameOrigin(frame.origin)
            window.orderBack(nil)
        }

        func close() {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }
}
