import Foundation
import Testing
@testable import MyCoderServices

@Suite("Passive chat turn display policy")
struct ChatTurnDisplayPolicyTests {
    private typealias Policy = ChatTurnDisplayPolicy
    private typealias Row = Policy.Row

    private let owner = Policy.Owner(
        windowID: UUID(), chatID: "fixture-chat", displayGeneration: UUID()
    )

    private func completeTurn(_ number: Int, responses: Int = 2) -> [Row] {
        [Row(id: "u\(number)", kind: .user(.complete))]
            + (1...responses).map { Row(id: "a\(number)-\($0)", kind: .response) }
            + [Row(id: "note\(number)", kind: .other)]
    }

    private func thirteenTurns() -> [Row] {
        (1...13).flatMap { completeTurn($0, responses: $0 == 8 ? 65 : ($0 % 3) + 1) }
    }

    private func project(
        _ rows: [Row], earlier: Bool = false, newer: Bool = false, contiguous: Bool = true
    ) -> Policy.Projection {
        Policy.project(rows: rows, owner: owner, contiguousRowsConfirmed: contiguous,
                       earlierRowsPossible: earlier, newerRowsPossible: newer)
    }

    private func retainedIDs(_ projection: Policy.Projection, rows: [Row]) -> [String] {
        projection.initialRetainedRanges.flatMap { rows[$0].map(\.id) }
    }

    @Test("Ten latest user requests include unfinished tail, whole 65-response group and unknown prefix")
    func exactLatestUserRequestBoundaries() {
        let prefix = [
            Row(id: "partial-a", kind: .response),
            Row(id: "partial-note", kind: .other),
        ]
        let turns = (1...13).map { completeTurn($0, responses: $0 == 8 ? 65 : ($0 % 3) + 1) }
        let tail = [
            Row(id: "u14", kind: .user(.incomplete)),
            Row(id: "a14-1", kind: .response, protection: [.active]),
        ]
        let rows = prefix + turns.flatMap { $0 } + tail
        let projection = project(rows, earlier: true)
        let expected = (prefix + turns.suffix(9).flatMap { $0 } + tail).map(\.id)

        #expect(projection.boundaryStatus == .ready)
        #expect(projection.hasUnanchoredPrefix)
        #expect(projection.knownUserRequestCount == 14)
        #expect(projection.olderUnprotectedRequestIDs == ["u1", "u2", "u3", "u4"])
        #expect(retainedIDs(projection, rows: rows) == expected)
        #expect(Set(expected).count == expected.count)
        let longTurn = projection.turns.first(where: { $0.userAnchorID == "u8" })
        #expect(longTurn?.range.count == 67)
        #expect(expected.contains("a8-1"))
        #expect(expected.contains("a8-65"))
        #expect(projection.turns.last?.state == .incomplete)
    }

    @Test("Visible, pinned and active rows preserve their whole older request groups")
    func protectedAndUnknownOlderTurnsRemain() {
        let oldUnknowns = [
            Row(id: "unknown-u", kind: .user(.unknown)),
            Row(id: "unknown-a", kind: .response),
            Row(id: "user-only", kind: .user(.complete)),
            Row(id: "user-only-note", kind: .other),
            Row(id: "unfinished-u", kind: .user(.incomplete)),
            Row(id: "unfinished-a", kind: .response),
        ]
        let rows = oldUnknowns + thirteenTurns().map { row in
            switch row.id {
            case "a1-1": return Row(id: row.id, kind: row.kind, protection: [.active])
            case "u2": return Row(id: row.id, kind: row.kind, protection: [.pinned])
            case "note3": return Row(id: row.id, kind: row.kind, protection: [.visible])
            default: return row
            }
        }
        let projection = project(rows)
        #expect(projection.knownUserRequestCount == 16)
        #expect(projection.turns.first(where: { $0.userAnchorID == "u1" })?.state == .unknown)
        #expect(projection.turns.prefix(3).map(\.state) == [.unknown, .unknown, .incomplete])
        #expect(projection.olderUnprotectedRequestIDs == ["unknown-u", "user-only", "unfinished-u"])
        #expect(retainedIDs(projection, rows: rows) == thirteenTurns().map(\.id))
        #expect(projection.turns.first(where: { $0.userAnchorID == "u1" })?.protection == [.active])
        #expect(projection.turns.first(where: { $0.userAnchorID == "u2" })?.protection == [.pinned])
        #expect(projection.turns.first(where: { $0.userAnchorID == "u3" })?.protection == [.visible])
    }

    @Test("An active newest request consumes one of ten user-anchor slots")
    func newestActiveRequestCounts() {
        let rows = thirteenTurns().map { row in
            row.id == "a13-1" ? Row(id: row.id, kind: row.kind, protection: [.active]) : row
        }
        let projection = project(rows)
        // Exact whole-turn boundaries, not string prefixes on colliding IDs.
        let omittedIDs = Set((1...3).flatMap { completeTurn($0, responses: ($0 % 3) + 1) }.map(\.id))
        #expect(projection.knownUserRequestCount == 13)
        #expect(projection.turns.last?.state == .unknown)
        #expect(projection.olderUnprotectedRequestIDs == ["u1", "u2", "u3"])
        #expect(retainedIDs(projection, rows: rows) == rows.filter { !omittedIDs.contains($0.id) }.map(\.id))
    }

    @Test("Unknown prefix never counts; exactly ten user anchors suffice, nine need earlier rows")
    func earlierRowsAndShortHistory() {
        let rows = [Row(id: "cut-a", kind: .response)]
            + (1...9).flatMap { completeTurn($0) }
            + [Row(id: "unknown-u", kind: .user(.complete))]
        let partial = project(rows, earlier: true)
        let fromStart = project(rows)

        #expect(partial.boundaryStatus == .ready)
        #expect(partial.hasUnanchoredPrefix)
        #expect(partial.knownUserRequestCount == 10)
        #expect(partial.turns.last?.state == .unknown)
        #expect(partial.olderUnprotectedRequestIDs.isEmpty)
        #expect(retainedIDs(partial, rows: rows) == rows.map(\.id))
        #expect(fromStart.boundaryStatus == .ready)
        #expect(retainedIDs(fromStart, rows: rows) == rows.map(\.id))

        let nine = Array(rows.dropLast())
        let shorter = project(nine, earlier: true)
        #expect(shorter.boundaryStatus == .earlierRowsNeeded)
        #expect(shorter.knownUserRequestCount == 9)
        #expect(shorter.olderUnprotectedRequestIDs.isEmpty)
        #expect(retainedIDs(shorter, rows: nine) == nine.map(\.id))
        #expect(project(nine).boundaryStatus == .ready)
    }

    @Test("A missing newer boundary or invalid row IDs never hides anything")
    func unknownTailAndInvalidIdentitiesFailClosed() {
        let rows = thirteenTurns()
        let beforeEnd = project(rows, newer: true)
        #expect(beforeEnd.boundaryStatus == .newerRowsNeeded)
        #expect(beforeEnd.turns.last?.state == .unknown)
        #expect(beforeEnd.olderUnprotectedRequestIDs.isEmpty)
        #expect(retainedIDs(beforeEnd, rows: rows) == rows.map(\.id))

        for invalid in [
            rows + [rows[0]],
            rows + [Row(id: "", kind: .response)],
        ] {
            let projection = project(invalid)
            #expect(projection.boundaryStatus == .invalidRows)
            #expect(projection.olderUnprotectedRequestIDs.isEmpty)
            #expect(retainedIDs(projection, rows: invalid) == invalid.map(\.id))
        }
    }

    @Test("Missing interior rows cannot be inferred from unique ordered IDs")
    func unconfirmedContiguityRetainsAllAndDeniesRelease() {
        // Omitting one middle response creates a visually plausible but
        // discontinuous sequence. Only the caller can attest continuity.
        let rows = thirteenTurns().filter { $0.id != "a8-17" }
        let projection = project(rows, contiguous: false)
        #expect(projection.boundaryStatus == .continuityNotConfirmed)
        #expect(projection.turns.isEmpty)
        #expect(projection.knownUserRequestCount == 0)
        #expect(projection.olderUnprotectedRequestIDs.isEmpty)
        #expect(retainedIDs(projection, rows: rows) == rows.map(\.id))

        let t0 = ContinuousClock.now
        let receipt = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1", lastViewedAt: t0)
        #expect(!release(receipt, projection: projection, now: t0.advanced(by: .seconds(300))))
        #expect(project([], contiguous: false).boundaryStatus == .continuityNotConfirmed)
    }

    @Test("Consecutive user anchors count even when one has no stored response")
    func consecutiveAnchorsCountUnansweredRequests() {
        let rows = thirteenTurns() + [
            Row(id: "u14", kind: .user(.complete)),
            Row(id: "u15", kind: .user(.complete)),
            Row(id: "a15-1", kind: .response),
        ]
        let projection = project(rows)
        let omitted = Set((1...5).flatMap { completeTurn($0, responses: ($0 % 3) + 1) }.map(\.id))
        #expect(projection.knownUserRequestCount == 15)
        #expect(projection.turns.first(where: { $0.userAnchorID == "u14" })?.state == .unknown)
        #expect(projection.turns.first(where: { $0.userAnchorID == "u14" })?.range.count == 1)
        #expect(projection.turns.last?.state == .complete)
        #expect(projection.olderUnprotectedRequestIDs == ["u1", "u2", "u3", "u4", "u5"])
        #expect(retainedIDs(projection, rows: rows) == rows.filter { !omitted.contains($0.id) }.map(\.id))
    }

    @Test("Empty and entirely unanchored snapshots have no eviction candidates")
    func emptyAndPrefixOnly() {
        let empty = project([])
        #expect(empty.boundaryStatus == .ready)
        #expect(empty.turns.isEmpty)
        #expect(empty.initialRetainedRanges.isEmpty)
        #expect(empty.olderUnprotectedRequestIDs.isEmpty)
        #expect(project([], earlier: true).boundaryStatus == .earlierRowsNeeded)

        let orphaned = [
            Row(id: "orphan-a", kind: .response),
            Row(id: "orphan-note", kind: .other),
        ]
        let prefixOnly = project(orphaned, earlier: true)
        #expect(prefixOnly.boundaryStatus == .earlierRowsNeeded)
        #expect(prefixOnly.hasUnanchoredPrefix)
        #expect(prefixOnly.knownUserRequestCount == 0)
        #expect(prefixOnly.olderUnprotectedRequestIDs.isEmpty)
        #expect(retainedIDs(prefixOnly, rows: orphaned) == orphaned.map(\.id))
    }

    private func release(
        _ receipt: Policy.RenderedCacheReceipt,
        projection: Policy.Projection,
        now: ContinuousClock.Instant,
        currentOwner: Policy.Owner? = nil,
        bottom: Bool = true,
        seeking: Bool = false,
        protection: Set<Policy.Protection> = []
    ) -> Bool {
        Policy.mayReleaseRenderedCache(
            receipt, from: projection, currentOwner: currentOwner ?? owner,
            confirmedBottom: bottom, searchingOrSeeking: seeking,
            currentProtection: protection, now: now
        )
    }

    @Test("Older structurally anchored failed, stopped and unanswered requests can release only with actual idle receipt")
    func outcomeDoesNotAuthorizeOrBlockIdleRelease() {
        let older: [Row] = [
            Row(id: "error-u", kind: .user(.complete)),
            Row(id: "error-a", kind: .response),
            Row(id: "stopped-u", kind: .user(.incomplete)),
            Row(id: "stopped-a", kind: .response),
            Row(id: "unknown-u", kind: .user(.unknown)),
            Row(id: "unknown-note", kind: .other),
            Row(id: "unanswered-u", kind: .user(.complete)),
        ]
        let recent = (1...10).flatMap { completeTurn($0) }
        let rows = older + recent
        let projection = project(rows)
        #expect(projection.knownUserRequestCount == 14)
        #expect(projection.olderUnprotectedRequestIDs == ["error-u", "stopped-u", "unknown-u", "unanswered-u"])
        #expect(retainedIDs(projection, rows: rows) == recent.map(\.id))
        let viewed = ContinuousClock.now
        for id in ["error-u", "stopped-u", "unknown-u", "unanswered-u"] {
            let receipt = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: id, lastViewedAt: viewed)
            #expect(!release(receipt, projection: projection, now: viewed.advanced(by: .seconds(299))))
            #expect(release(receipt, projection: projection, now: viewed.advanced(by: .seconds(300))))
            #expect(!release(receipt, projection: projection, now: viewed.advanced(by: .seconds(300)),
                             protection: [.active]))
            let noAccess = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: id, lastViewedAt: nil)
            #expect(!release(noAccess, projection: projection, now: viewed.advanced(by: .seconds(600))))
        }
    }

    @Test("Clock boundary is exactly 300 seconds after the latest actual view")
    func monotonicFiveMinuteBoundaryAndReread() {
        let projection = project(thirteenTurns())
        let t0 = ContinuousClock.now
        let receipt = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1", lastViewedAt: t0)
        #expect(!release(receipt, projection: projection, now: t0.advanced(by: .seconds(-1))))
        #expect(!release(receipt, projection: projection, now: t0.advanced(by: .seconds(299))))
        #expect(!release(receipt, projection: projection, now: t0.advanced(by: .milliseconds(299_999))))
        #expect(release(receipt, projection: projection, now: t0.advanced(by: .seconds(300))))
        #expect(release(receipt, projection: projection, now: t0.advanced(by: .seconds(301))))

        let reread = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1",
                                                 lastViewedAt: t0.advanced(by: .seconds(250)))
        #expect(!release(reread, projection: projection, now: t0.advanced(by: .seconds(300))))
        #expect(!release(reread, projection: projection, now: t0.advanced(by: .seconds(549))))
        #expect(release(reread, projection: projection, now: t0.advanced(by: .seconds(550))))

        let noAccess = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1", lastViewedAt: nil)
        #expect(!release(noAccess, projection: projection, now: t0.advanced(by: .seconds(600))))
    }

    @Test("Viewport, seeking and protection changes deny release even after 300 seconds")
    func currentVisibilityAndProjectionProtection() {
        let rows = thirteenTurns()
        let projection = project(rows)
        let t0 = ContinuousClock.now
        let now = t0.advanced(by: .seconds(300))
        let receipt = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1", lastViewedAt: t0)
        #expect(release(receipt, projection: projection, now: now))
        #expect(!release(receipt, projection: projection, now: now, bottom: false))
        #expect(!release(receipt, projection: projection, now: now, seeking: true))
        for protection in [Policy.Protection.visible, .active, .pinned] {
            #expect(!release(receipt, projection: projection, now: now, protection: [protection]))
        }

        let visibleRows = rows.map { row in
            row.id == "a1-1" ? Row(id: row.id, kind: row.kind, protection: [.visible]) : row
        }
        let visibleProjection = project(visibleRows)
        #expect(!visibleProjection.olderUnprotectedRequestIDs.contains("u1"))
        #expect(!release(receipt, projection: visibleProjection, now: now))
        let latest = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u13", lastViewedAt: t0)
        #expect(!release(latest, projection: projection, now: now))
        #expect(!release(receipt, projection: project(rows, newer: true), now: now))
    }

    @Test("Different window, chat, or remounted display cannot use an old owner's receipt")
    func exactDisplayOwnerIsolation() {
        let rows = thirteenTurns()
        let projection = project(rows)
        let t0 = ContinuousClock.now
        let now = t0.advanced(by: .seconds(300))
        let receipt = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1", lastViewedAt: t0)
        let otherOwners = [
            Policy.Owner(windowID: UUID(), chatID: owner.chatID, displayGeneration: owner.displayGeneration),
            Policy.Owner(windowID: owner.windowID, chatID: "other-chat", displayGeneration: owner.displayGeneration),
            Policy.Owner(windowID: owner.windowID, chatID: owner.chatID, displayGeneration: UUID()),
        ]

        for other in otherOwners {
            let otherProjection = Policy.project(rows: rows, owner: other, contiguousRowsConfirmed: true,
                                                 earlierRowsPossible: false, newerRowsPossible: false)
            let otherReceipt = Policy.RenderedCacheReceipt(owner: other, userAnchorID: "u1", lastViewedAt: t0)
            #expect(!release(receipt, projection: projection, now: now, currentOwner: other))
            #expect(!release(receipt, projection: otherProjection, now: now, currentOwner: other))
            #expect(!release(otherReceipt, projection: projection, now: now, currentOwner: other))
            #expect(release(otherReceipt, projection: otherProjection, now: now, currentOwner: other))
        }
    }
}
