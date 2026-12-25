import Foundation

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
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory),
                let adjacent = try PassiveVisualHistorySQL.residentPredecessors(connection,
                    sessionID: interval.sessionID, through: anchor, count: count + 1),
                let existing = adjacent.last, existing.key == first,
                PassiveVisualHistorySQL.exactPosition(existing.position, anchor) else { return nil }
            if count == 0 {
                guard PassiveVisualHistorySQL.exactPosition(anchor, lower) else { return nil }
                return .complete(firstLatestTenResidentIndex: 0)
            }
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
