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

    package var rowCount: Int { exact.rowCount }
    package var residentWindowStart: Int { exact.residentWindowStart }
    package var predecessorIDs: [String] { exact.prefix.map(\.id) }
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
            return .preceding(.init(exact: exact))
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
