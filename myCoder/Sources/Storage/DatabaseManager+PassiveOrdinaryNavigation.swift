import Foundation
import SQLite

/// The ordinary lazy feed has proved its exact persisted latest-ten coverage
/// in a metadata-only read. Complete is a boundary fact, not authority to
/// hide, trim, move, or release an existing canonical row.
package enum PassiveVisualHistoryOrdinaryNavigationPlan: Sendable {
    case complete(firstLatestTenResidentIndex: Int)
    case preceding(PassiveVisualHistoryOrdinaryNavigationReceipt)
}

/// Opaque receipt for one explicit ordinary local navigation page. Unlike
/// the saved-text preview, this read never materializes predecessor prose
/// or previously resident payload. The existing local canonical page reader
/// must return the exact actual rows before the caller's native admission.
package struct PassiveVisualHistoryOrdinaryNavigationReceipt: Sendable {
    let exact: PassiveVisualHistoryAdjacentPrefixReceipt
    let continuationFirst: LocalDisplayHistoryPosition

    package var rowCount: Int { exact.rowCount }
    package var residentWindowStart: Int { exact.residentWindowStart }
    package var predecessorIDs: [String] { exact.prefix.map(\.id) }

    /// - Input: exact actual raw keys and their current absolute window start.
    /// - Output: true only for the full immutable resident suffix of this issued receipt.
    /// - What: local guard, not permission to apply or proof of current DB epoch.
    /// - Dependencies: byte-exact resident keys and start.
    package func matchesResidentSuffix(_ keys: [PassiveVisualHistoryResidentKey],
                                       windowStart: Int) -> Bool {
        windowStart == exact.residentWindowStart && keys == exact.residentSuffix
    }
}

extension DatabaseManager {
    /// - Input: exact immutable latest-ten interval and current raw local resident suffix.
    /// - Output: exact resident boundary or one bounded predecessor receipt, nil if unproved.
    /// - What: read only indexed IDs/roles/positions of the existing tail plus
    ///   at most 40 missing preceding rows (at most 130 combined keys). No
    ///   prose, part queries, canonical writes or action.
    /// - Dependencies: exact owner/epoch, residentTail and absoluteCount.
    package func preparePassiveVisualHistoryOrdinaryNavigation(
        interval: PassiveVisualHistoryInterval, residentSuffix: [PassiveVisualHistoryResidentKey],
        residentWindowStart: Int, rowLimit: Int = 40
    ) throws -> PassiveVisualHistoryOrdinaryNavigationPlan? {
        guard (1...130).contains(residentSuffix.count), (1...40).contains(rowLimit),
              residentWindowStart >= 0, interval.rowCount > 0,
              let lower = interval.lower, let upper = interval.upper else { return nil }
        let missing = max(0, interval.rowCount - residentSuffix.count)
        let count = min(rowLimit, min(missing, 130 - residentSuffix.count))
        guard missing == 0 || count > 0 else { return nil }
        return try withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory),
                let total = try PassiveVisualHistorySQL.absoluteCount(connection, sessionID: interval.sessionID),
                total >= residentSuffix.count, total - residentSuffix.count == residentWindowStart,
                residentWindowStart >= count,
                let tail = try PassiveVisualHistorySQL.residentTail(connection, sessionID: interval.sessionID,
                    count: residentSuffix.count + count),
                Array(tail.suffix(residentSuffix.count)).map(\.key) == residentSuffix,
                let last = tail.last?.position, PassiveVisualHistorySQL.exactPosition(last, upper),
                Set(tail.map(\.key.id)).count == tail.count else { return nil }
            if count == 0 {
                let firstLatest = residentSuffix.count - interval.rowCount
                guard tail.indices.contains(firstLatest),
                      PassiveVisualHistorySQL.exactPosition(tail[firstLatest].position, lower) else { return nil }
                return .complete(firstLatestTenResidentIndex: firstLatest)
            }
            guard let first = tail.first?.position,
                  PassiveVisualHistorySQL.inRange(first, lower: lower, upper: upper),
                  (count == missing) == PassiveVisualHistorySQL.exactPosition(first, lower) else { return nil }
            let prefix = tail.prefix(count).map(\.key)
            let exact = PassiveVisualHistoryAdjacentPrefixReceipt(intervalID: interval.intervalID,
                residentSuffix: residentSuffix, prefix: prefix, residentWindowStart: residentWindowStart,
                expectedHasMore: residentWindowStart > count)
            return .preceding(.init(exact: exact, continuationFirst: first))
        }
    }

    /// - Input: exact prior issued page, actual current full raw keys and absolute window start.
    /// - Output: next contiguous metadata-only predecessor or exact latest-ten completion.
    /// - What: continue only the previously proven immutable sequence after
    ///   its full page appears in the actual resident feed. Keep each SQL read
    ///   to 40 new keys and the one existing anchor; no count or body reread.
    /// - Dependencies: prior opaque receipt, same DB epoch, indexed frontier.
    package func continuePassiveVisualHistoryOrdinaryNavigation(
        interval: PassiveVisualHistoryInterval, previousReceipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
        residentSuffix: [PassiveVisualHistoryResidentKey], residentWindowStart: Int, rowLimit: Int = 40
    ) throws -> PassiveVisualHistoryOrdinaryNavigationPlan? {
        let previous = previousReceipt.exact
        let anchor = previousReceipt.continuationFirst
        guard previous.intervalID == interval.intervalID, (1...40).contains(rowLimit),
              (1...40).contains(previous.rowCount), previous.residentWindowStart >= previous.rowCount,
              residentWindowStart == previous.residentWindowStart - previous.rowCount,
              residentSuffix.count >= previous.rowCount,
              residentSuffix.count - previous.rowCount == previous.residentSuffix.count,
              residentSuffix.prefix(previous.rowCount).elementsEqual(previous.prefix),
              residentSuffix.dropFirst(previous.rowCount).elementsEqual(previous.residentSuffix),
              interval.rowCount >= residentSuffix.count, let first = residentSuffix.first,
              first.id.utf8.elementsEqual(anchor.id.utf8),
              let lower = interval.lower, let upper = interval.upper,
              PassiveVisualHistorySQL.inRange(anchor, lower: lower, upper: upper) else { return nil }
        let missing = interval.rowCount - residentSuffix.count
        let count = min(rowLimit, missing)
        guard residentWindowStart >= count else { return nil }
        return try withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory) else { return nil }
            return try Self.ordinaryPlanFromFrontier(connection, interval: interval, anchor: anchor,
                residentSuffix: residentSuffix, residentWindowStart: residentWindowStart, count: count)
        }
    }

    /// - Input: fresh exact interval and actual large already-resident local tail after stale prior authority.
    /// - Output: one newly verified adjacent page or exact resident latest-ten boundary.
    /// - What: exceptional explicit recovery, not automatic retry. Validate the
    ///   whole existing immutable key sequence in bounded overlapping keyset
    ///   chunks in this one unchanged DB snapshot; never read resident bodies.
    /// - Dependencies: exact owner/epoch, absolute count, indexed frontier walk.
    package func recoverPassiveVisualHistoryOrdinaryNavigation(
        interval: PassiveVisualHistoryInterval, residentSuffix: [PassiveVisualHistoryResidentKey],
        residentWindowStart: Int, rowLimit: Int = 40
    ) throws -> PassiveVisualHistoryOrdinaryNavigationPlan? {
        guard residentSuffix.count >= 130, (1...40).contains(rowLimit), residentWindowStart >= 0,
              Set(residentSuffix.map(\.id)).count == residentSuffix.count,
              interval.rowCount > 0, let lower = interval.lower, let upper = interval.upper else { return nil }
        return try withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory),
                let total = try PassiveVisualHistorySQL.absoluteCount(connection, sessionID: interval.sessionID),
                total >= residentSuffix.count, total - residentSuffix.count == residentWindowStart,
                let verified = try Self.verifyRecoveryFrontier(connection, sessionID: interval.sessionID,
                    residentSuffix: residentSuffix, upper: upper, lower: lower,
                    lowerIndex: residentSuffix.count - interval.rowCount) else { return nil }
            if residentSuffix.count >= interval.rowCount {
                guard verified.lowerConfirmed else { return nil }
                return .complete(firstLatestTenResidentIndex: residentSuffix.count - interval.rowCount)
            }
            guard PassiveVisualHistorySQL.inRange(verified.first, lower: lower, upper: upper) else { return nil }
            let count = min(rowLimit, interval.rowCount - residentSuffix.count)
            guard residentWindowStart >= count else { return nil }
            return try Self.ordinaryPlanFromFrontier(connection, interval: interval, anchor: verified.first,
                residentSuffix: residentSuffix, residentWindowStart: residentWindowStart, count: count)
        }
    }

    /// - Input: exact current resident tail and persisted upper/lower positions from its fresh interval.
    /// - Output: verified first position and exact retained boundary presence, or nil.
    /// - What: walk backwards in at most 41 returned keys per statement:
    ///   first chunk is bounded at 41, later chunks overlap the exact already
    ///   proved first key and add at most 40. No accumulated database row list.
    /// - Dependencies: strict snapshot, exact keyset query and actual raw keys.
    private static func verifyRecoveryFrontier(
        _ connection: Connection, sessionID: String, residentSuffix: [PassiveVisualHistoryResidentKey],
        upper: LocalDisplayHistoryPosition, lower: LocalDisplayHistoryPosition, lowerIndex: Int
    ) throws -> (first: LocalDisplayHistoryPosition, lowerConfirmed: Bool)? {
        var remaining = residentSuffix.count
        var frontier = upper
        var initial = true
        var lowerConfirmed = false
        while remaining > 0 {
            guard !Task.isCancelled else { return nil }
            let count = min(initial ? 41 : 40, remaining)
            guard let rows = try PassiveVisualHistorySQL.residentPredecessors(connection,
                sessionID: sessionID, through: frontier, count: count + (initial ? 0 : 1)),
                let first = rows.first?.position else { return nil }
            if !initial {
                guard residentSuffix.indices.contains(remaining),
                      rows.last?.key == residentSuffix[remaining] else { return nil }
            }
            let start = remaining - count
            let newRows = rows.prefix(count)
            guard newRows.map(\.key).elementsEqual(residentSuffix[start..<remaining]) else { return nil }
            if (start..<remaining).contains(lowerIndex) {
                lowerConfirmed = PassiveVisualHistorySQL.exactPosition(rows[lowerIndex - start].position, lower)
            }
            frontier = first
            remaining = start
            initial = false
        }
        return (frontier, lowerConfirmed)
    }

    /// - Input: already verified current raw suffix and exact persisted first row anchor.
    /// - Output: one bounded adjacent receipt or proven full logical interval.
    /// - What: same strict one-step boundary proof for continued and recovered
    ///   local UI navigation; no canonical payload or action is touched.
    /// - Dependencies: current snapshot, exact frontier and canonical alias veto.
    private static func ordinaryPlanFromFrontier(
        _ connection: Connection, interval: PassiveVisualHistoryInterval, anchor: LocalDisplayHistoryPosition,
        residentSuffix: [PassiveVisualHistoryResidentKey], residentWindowStart: Int, count: Int
    ) throws -> PassiveVisualHistoryOrdinaryNavigationPlan? {
        guard let lower = interval.lower, let upper = interval.upper, let first = residentSuffix.first,
              !Task.isCancelled, (0...40).contains(count), residentWindowStart >= count,
              let adjacent = try PassiveVisualHistorySQL.residentPredecessors(connection,
                sessionID: interval.sessionID, through: anchor, count: count + 1),
              let existing = adjacent.last, existing.key == first,
              PassiveVisualHistorySQL.exactPosition(existing.position, anchor) else { return nil }
        if count == 0 {
            guard PassiveVisualHistorySQL.exactPosition(anchor, lower) else { return nil }
            return .complete(firstLatestTenResidentIndex: 0)
        }
        let missing = interval.rowCount - residentSuffix.count
        guard let next = adjacent.first?.position,
              PassiveVisualHistorySQL.inRange(next, lower: lower, upper: upper),
              (count == missing) == PassiveVisualHistorySQL.exactPosition(next, lower) else { return nil }
        let prefix = adjacent.dropLast().map(\.key)
        // The canonical UI still uses String-keyed dictionaries. Reject
        // alias or exact duplicate prefixes before any handoff. The
        // preceding proof already established the resident IDs are unique.
        var ids = Set(residentSuffix.map(\.id))
        guard ids.count == residentSuffix.count,
              prefix.allSatisfy({ ids.insert($0.id).inserted }) else { return nil }
        let exact = PassiveVisualHistoryAdjacentPrefixReceipt(intervalID: interval.intervalID,
            residentSuffix: residentSuffix, prefix: prefix, residentWindowStart: residentWindowStart,
            expectedHasMore: residentWindowStart > count)
        return .preceding(.init(exact: exact, continuationFirst: next))
    }

    /// - Input: exact issued ordinary receipt and actual prepared local canonical page keys.
    /// - Output: true only for identical owner/epoch/start/order/roles and bounded predecessor.
    /// - What: reuse the existing exact admission check; receipt proves identity,
    ///   not permission to apply history or any native/action behavior.
    /// - Dependencies: V4 prepared page receipt validator.
    package func authorizesPassiveVisualHistoryOrdinaryNavigation(
        interval: PassiveVisualHistoryInterval, receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
        currentResident: [PassiveVisualHistoryResidentKey], currentWindowStart: Int?,
        preparedPrefix: [PassiveVisualHistoryResidentKey], preparedStart: Int, preparedHasMore: Bool
    ) throws -> Bool {
        try authorizesPassiveVisualHistoryPreparedPage(interval: interval, receipt: receipt.exact,
            currentResident: currentResident, currentWindowStart: currentWindowStart,
            preparedPrefix: preparedPrefix, preparedStart: preparedStart, preparedHasMore: preparedHasMore)
    }
}
