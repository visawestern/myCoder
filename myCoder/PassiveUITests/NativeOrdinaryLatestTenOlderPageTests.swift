import AppKit
import Foundation
import Synchronization
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
@testable import MyCoderUI

private final class LatestTenRepairFailures: Sendable {
    private let lines = Mutex<[String]>([])
    func record(_ line: String) { lines.withLock { $0.append(line) } }
    func snapshot() -> [String] { lines.withLock { $0 } }
}

/// The fixture deliberately saves one unfinished response. Normal local
/// read recovery tries to persist its repaired copy; query_only must deny
/// that write, and the existing test diagnostic sink must keep it off disk.
@MainActor
func loadSyntheticLatestTenHistory(store: MessageStore, db: DatabaseManager,
                                  sessionID: String, unfinishedID: String) throws {
    let failures = LatestTenRepairFailures()
    _ = AppLog.$failureSink.withValue({ failures.record($0) }) {
        store.loadFromDatabase(sessionId: sessionID, limit: ChatWindowLogic.initialTail, deferNavigator: false)
    }
    let observed = failures.snapshot()
    try #require(observed.count == 1 && observed.first?.hasPrefix("⚠️ Persist interrupted-turn repair failed:") == true)
    let saved = try db.getMessageTail(sessionId: sessionID, take: 1)
    let latest = try #require(saved.first)
    #expect(latest.id == unfinishedID && !latest.isFinished)
}

@MainActor
extension NativePassiveEagerRevealControllerTests {
    @Test("Explicit older ordinary pages show previously absent native rows and preserve the reader's actual anchor")
    func nativeOrdinaryOlderRowsBecomeVisible() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        try #require(!NSScreen.screens.isEmpty)
        let fixture = try LatestTenNativeFixture(useWitness: true)
        let mount = Mount(LatestTenNativeContent(fixture: fixture))
        let stock = ChatScrollBridge.shared
        stock.detach()
        defer { fixture.subscription?.cancel(); fixture.runtime.suspend(); stock.detach(); mount.close() }
        let initialIDs = fixture.store.messages.map(\.id)
        try #require(initialIDs.count == 60)
        _ = try await settled(mount, rowID: "u12-a79") { $0.rowVisible }
        let scroll = try #require(scrolls(in: mount.host).first)
        let document = try #require(scroll.documentView)
        stock.attach(from: document)

        try await performLatestTenPage(fixture, mount: mount, scroll: scroll, expectedCount: 100, denyFirst: false)
        let firstReading = try await readNewPrefix(fixture, absentFrom: initialIDs, mount: mount, scroll: scroll)
        let firstIDs = fixture.store.messages.map(\.id)
        try await performLatestTenPage(fixture, mount: mount, scroll: scroll, expectedCount: 106,
            denyFirst: false, priorVisibleID: firstReading.rowID)
        let secondReading = try await readNewPrefix(fixture, absentFrom: firstIDs, mount: mount, scroll: scroll)
        #expect(fixture.store.messages.map(\.id) == fixture.expected)
        let completeCapture = try fixture.navigationCapture()
        let completed = await fixture.prepare(completeCapture)
        let plan = try #require(completed)
        guard case .complete(let first) = plan.navigation else {
            Issue.record("Latest-ten boundary must first be resident")
            return
        }
        #expect(first == 0)

        // The actual unchanged ordinary local stock path is used beyond the
        // latest-ten boundary, with the existing exact lazy reader anchor.
        let beforeOlder = fixture.store.messages.map(\.id)
        let oldAnchor = try await latestTenReadingAnchor(fixture, mount: mount, scroll: scroll)
        try #require(oldAnchor.rowID == secondReading.rowID)
        let nativeID = try #require(fixture.runtime.beginPage())
        let applied = await fixture.applyStockPage(requestID: nativeID)
        try #require(applied)
        let restored = try await settled(mount, rowID: oldAnchor.rowID) {
            $0.rowVisible && abs($0.rowTopInViewport - oldAnchor.viewportY) < 1 / oldAnchor.scale
        }
        #expect(abs(restored.rowTopInViewport - oldAnchor.viewportY) < 1 / oldAnchor.scale)
        let older = ["earlier", "u0", "u0-a0", "u0-a1", "u1", "u1-a0", "u1-a1", "u2", "u2-a0", "u2-a1"]
        #expect(fixture.store.messages.map(\.id) == older + beforeOlder)
        #expect(fixture.store.visibleWindowStart == 0 && !fixture.store.hasMoreMessages)
        _ = try await readNewPrefix(fixture, absentFrom: beforeOlder, mount: mount, scroll: scroll)
        try await readOlderRequestAndAnswer(older, fixture: fixture, mount: mount, scroll: scroll)
        #expect(fixture.proxyCount == 3 && fixture.stockHookCount == 0)
        #expect(stock.prependAnchor == nil && stock.prependRowAnchor == nil)
        #expect(fixture.database.isInMemory && scrolls(in: mount.host).first === scroll)
    }

    /// - Input: the real previous canonical IDs and native accepted new body.
    /// - Output: a newly prepended actual native visible reading row.
    /// - What: explicit test reader movement, not a delayed automatic scroll.
    ///   The earlier absent prefix really contains visible prose in this clip.
    /// - Dependencies: exact current marker publication and actual MessageRows.
    private func readNewPrefix(_ fixture: LatestTenNativeFixture, absentFrom prior: [String],
                               mount: Mount, scroll: NSScrollView) async throws -> PassiveLazyNativeRowSample {
        let current = fixture.store.messages.map(\.id)
        try #require(current.count > prior.count && Array(current.suffix(prior.count)) == prior)
        let prefix = Set(current.prefix(current.count - prior.count))
        try #require(prefix.isDisjoint(with: prior))
        let reading = try await latestTenReadingAnchor(fixture, mount: mount, scroll: scroll)
        try #require(prefix.contains(reading.rowID) && !prior.contains(reading.rowID))
        let visible = visibleProseIDs(prefix, fixture: fixture, mount: mount, scroll: scroll)
        try #require(!visible.isEmpty, "A newly resident row must contribute an actual clipped native glyph")
        return reading
    }

    /// - Input: the actual older-than-latest-ten local prefix.
    /// - Output: a persisted older user's request and its answer really observed.
    /// - What: bounded explicit local reader movements near the old prefix, not
    ///   a proxy seek or generated content. Positive glyph proof, not mere IDs.
    /// - Dependencies: real owned native clip and actual stored MessageRows.
    private func readOlderRequestAndAnswer(_ older: [String], fixture: LatestTenNativeFixture,
                                           mount: Mount, scroll: NSScrollView) async throws {
        let prefix = Set(older)
        let pairs = [("u0", "u0-a0"), ("u1", "u1-a0"), ("u2", "u2-a0")]
        var seen = Set<String>()
        for _ in 0..<8 {
            mount.host.layoutSubtreeIfNeeded()
            mount.window.displayIfNeeded()
            seen.formUnion(visibleProseIDs(prefix, fixture: fixture, mount: mount, scroll: scroll))
            if pairs.contains(where: { seen.contains($0.0) && seen.contains($0.1) }) { return }
            let sample = try #require(fixture.runtime.registry.visibleAnchor(stamp: fixture.publication.stamp, ledger: fixture.ledger))
            let target = min(sample.maxOffsetY - 1 / sample.scale, sample.offsetY + sample.viewportHeight / 2)
            try #require(target > sample.offsetY)
            try move(scroll, from: sample.offsetY, to: target)
            try await Task.sleep(for: .milliseconds(12))
        }
        Issue.record("The explicit older ordinary request and its answer were not both natively visible")
    }

    /// - Input: exact candidate older IDs and their actual native row markers.
    /// - Output: IDs with a real laid-out matching prose glyph clipped inside
    ///   that row's physical viewport rectangle.
    /// - What: matching repeated answers in a different row cannot count;
    ///   no additional TextKit layout or offscreen bitmap is requested.
    /// - Dependencies: native registry sample, same window/clip and glyph check.
    private func visibleProseIDs(_ ids: Set<String>, fixture: LatestTenNativeFixture,
                                 mount: Mount, scroll: NSScrollView) -> Set<String> {
        let leaves = olderPageTextViews(in: mount.host)
        let clip = scroll.contentView
        return Set(fixture.store.messages.compactMap { message -> String? in
            guard ids.contains(message.id),
                  let sample = fixture.runtime.registry.sample(rowID: message.id, stamp: fixture.publication.stamp,
                                                                 ledger: fixture.ledger) else { return nil }
            let y = clip.isFlipped ? clip.bounds.minY + sample.viewportY
                : clip.bounds.maxY - sample.viewportY - sample.rowHeight
            let row = NSRect(x: clip.bounds.minX, y: y, width: clip.bounds.width, height: sample.rowHeight)
            let visibleRow = row.intersection(clip.bounds)
            let match = leaves.contains { leaf in
                guard leaf.window === mount.window, leaf.enclosingScrollView === scroll,
                      !leaf.isHiddenOrHasHiddenAncestor,
                      leaf.textStorage?.string.trimmingCharacters(in: .whitespacesAndNewlines) == message.content else { return false }
                let visible = leaf.visibleRect.intersection(leaf.convert(visibleRow, from: clip))
                return PassiveVisibleProseDraw.containsLaidOutProseGlyph(leaf, visible: visible)
            }
            return match ? message.id : nil
        })
    }

    private func olderPageTextViews(in root: NSView) -> [PathClickTextView] {
        if let leaf = root as? PathClickTextView { return [leaf] }
        return root.subviews.flatMap { olderPageTextViews(in: $0) }
    }
}
