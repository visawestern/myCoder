import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: exact saved session, project root, directory and prepared connection generation.
    /// - Output: immutable logical latest-ten interval (including unfinished,
    ///   stopped, failed and unanswered requests) or nil if ownership is unknown.
    /// - What: metadata-only indexed reads inside one snapshot. No message
    ///   body, reasoning, part payload, context, write or active feed read.
    /// - Dependencies: PassiveVisualHistorySQL, preparedReceipt.
    package func openPassiveVisualHistory(
        sessionID: String, projectRoot: String, sessionDirectory: String,
        expectedGeneration: DatabaseStartupReadReceipt
    ) throws -> PassiveVisualHistoryInterval? {
        guard PassiveVisualHistorySQL.isIdentifier(sessionID),
              PassiveVisualHistorySQL.isDirectory(sessionDirectory),
              !projectRoot.isEmpty, PassiveVisualHistorySQL.isDirectory(projectRoot) else { return nil }
        return try withPassiveVisualSnapshot(generation: expectedGeneration) { connection, stamp in
            guard try PassiveVisualHistorySQL.ownsSession(
                connection, sessionID: sessionID, projectRoot: projectRoot, directory: sessionDirectory) else { return nil }
            return try passiveVisualInterval(connection: connection, sessionID: sessionID,
                projectRoot: projectRoot, directory: sessionDirectory, generation: expectedGeneration, stamp: stamp)
        }
    }

    /// - Input: a current logical interval, exact issued before/after cursor and bounded viewport row limit.
    /// - Output: ordered logical rows and optional adjacent cursors, or nil for stale/foreign/invalid input.
    /// - What: select only requested in-range keyset rows; materialize only bounded
    ///   fallback and text parts, retaining exact placeholders for omitted payload.
    ///   No heavy parts, metadata bodies, reasoning, model data or writes.
    /// - Dependencies: immutable interval stamp, PassiveVisualHistorySQL.
    package func readPassiveVisualHistoryPage(
        interval: PassiveVisualHistoryInterval, direction: PassiveVisualHistoryPageDirection,
        cursor: PassiveVisualHistoryCursor? = nil, rowLimit: Int = 20, includePreviewText: Bool = true
    ) throws -> PassiveVisualHistoryStoredPage? {
        guard (1...60).contains(rowLimit),
              let plan = passiveVisualPagePlan(interval: interval, direction: direction,
                                               cursor: cursor, rowLimit: rowLimit) else { return nil }
        return try withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            guard try PassiveVisualHistorySQL.ownsSession(
                connection, sessionID: interval.sessionID, projectRoot: interval.projectRoot,
                directory: interval.sessionDirectory),
                try PassiveVisualHistorySQL.validCursor(connection, sessionID: interval.sessionID, cursor: cursor)
            else { return nil }
            if plan.count == 0 {
                return .init(rows: [], olderCursor: nil, newerCursor: nil)
            }
            guard let lower = interval.lower, let upper = interval.upper,
                let metadata = try PassiveVisualHistorySQL.pageMetadata(connection, sessionID: interval.sessionID,
                    lower: lower, upper: upper, direction: direction, cursor: cursor, count: plan.count,
                    includePreviewText: includePreviewText),
                metadata.count == plan.count else { return nil }
            return try PassiveVisualHistorySQL.materialize(connection, interval: interval, metadata: metadata,
                startIndex: plan.start, direction: direction, includePreviewText: includePreviewText)
        }
    }

    /// - Input: The first visible receipt at or before the latest ten and one explicit older request.
    /// - Output: The exact adjacent 1...40 earlier rows. Negative ordinals stay outside the original interval.
    /// - What: Verify both ends in the same snapshot without extending the default opening or walking the chat.
    /// - Dependencies: PassiveVisualHistorySQL keyset reads and original generation.
    package func readEarlierInlinePage(interval: PassiveVisualHistoryInterval,
                                       before first: PassiveVisualHistoryRowReceipt, count: Int,
                                       includePreviewText: Bool = true) throws -> PassiveVisualHistoryStoredPage? {
        guard (1...40).contains(count), first.intervalID == interval.intervalID,
              first.index <= 0, first.index >= Int.min + count, let lower = interval.lower,
              first.index == 0 ? PassiveVisualHistorySQL.exactPosition(first.position, lower)
                               : PassiveVisualHistorySQL.less(first.position, lower) else { return nil }
        return try withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            let sql = PassiveVisualHistorySQL.self
            guard try sql.ownsSession(connection, sessionID: interval.sessionID, projectRoot: interval.projectRoot,
                                      directory: interval.sessionDirectory),
                  let keys = try sql.residentPredecessors(connection, sessionID: interval.sessionID,
                                                          through: first.position, count: count + 1),
                  let start = keys.first?.position, let end = keys.dropLast().last?.position,
                  let metadata = try sql.pageMetadata(connection, sessionID: interval.sessionID, lower: start,
                      upper: end, direction: .older, cursor: nil, count: count,
                      includePreviewText: includePreviewText) else { return nil }
            return try sql.materialize(connection, interval: interval, metadata: metadata,
                startIndex: first.index - count, direction: .older, includePreviewText: includePreviewText)
        }
    }

    /// - Input: a current immutable interval and the issued aggregate-omitted row receipt.
    /// - Output: that bounded visible row only, or nil for stale/ineligible/foreign keys.
    /// - What: repeat exact persisted owner and row checks inside the original
    ///   epoch, reading only independently bounded prose. No canonical expansion.
    /// - Dependencies: PassiveVisualHistorySQL, withPassiveVisualSnapshot.
    package func readPassiveVisualHistoryRow(
        interval: PassiveVisualHistoryInterval, receipt: PassiveVisualHistoryRowReceipt
    ) throws -> PassiveVisualHistoryStoredRow? {
        guard receipt.intervalID == interval.intervalID, receipt.allowsIndividualRead,
              (0..<interval.rowCount).contains(receipt.index),
              let lower = interval.lower, let upper = interval.upper,
              PassiveVisualHistorySQL.inRange(receipt.position, lower: lower, upper: upper) else { return nil }
        return try withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory),
                let metadata = try PassiveVisualHistorySQL.rowMetadata(connection, sessionID: interval.sessionID,
                    position: receipt.position) else { return nil }
            return try PassiveVisualHistorySQL.materializeRow(connection, interval: interval,
                metadata: metadata, receipt: receipt)
        }
    }

    /// - Input: opening, actual raw resident suffix, absolute start and bounded requested page size.
    /// - Output: a bounded read-only adjacent prefix and exact handoff receipt, or nil.
    /// - What: verify the latest canonical IDs/roles/order from metadata only;
    ///   then read only preceding saved prose in the same unchanged epoch.
    /// - Dependencies: immutable interval, residentTail and V3 page materialization.
    package func readPassiveVisualHistoryAdjacentPrefix(
        interval: PassiveVisualHistoryInterval, residentSuffix: [PassiveVisualHistoryResidentKey],
        residentWindowStart: Int, rowLimit: Int = 40, includePreviewText: Bool = true
    ) throws -> PassiveVisualHistoryStoredAdjacentPrefix? {
        guard (1...60).contains(residentSuffix.count), (1...40).contains(rowLimit),
              residentWindowStart >= 0, interval.rowCount > residentSuffix.count,
              let lower = interval.lower, let upper = interval.upper else { return nil }
        return try withPassiveVisualSnapshot(generation: interval.generation, requiredStamp: interval.readStamp) {
            connection, _ in
            guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory),
                let total = try PassiveVisualHistorySQL.absoluteCount(connection, sessionID: interval.sessionID),
                total >= residentSuffix.count, total - residentSuffix.count == residentWindowStart,
                let tail = try PassiveVisualHistorySQL.residentTail(connection, sessionID: interval.sessionID,
                    count: residentSuffix.count),
                tail.map(\.key) == residentSuffix, let first = tail.first?.position, let last = tail.last?.position,
                PassiveVisualHistorySQL.exactPosition(last, upper),
                PassiveVisualHistorySQL.inRange(first, lower: lower, upper: upper) else { return nil }
            let cursor = PassiveVisualHistoryCursor(position: first, index: interval.rowCount - tail.count,
                                                    intervalID: interval.intervalID)
            let count = min(rowLimit, cursor.index)
            guard residentWindowStart >= count, count > 0,
                  let metadata = try PassiveVisualHistorySQL.pageMetadata(connection, sessionID: interval.sessionID,
                    lower: lower, upper: upper, direction: .older, cursor: cursor, count: count,
                    includePreviewText: includePreviewText),
                  let prefix = Self.passiveAdjacentKeys(metadata, residentSuffix: residentSuffix),
                  let page = try PassiveVisualHistorySQL.materialize(connection, interval: interval, metadata: metadata,
                    startIndex: cursor.index - count, direction: .older,
                    includePreviewText: includePreviewText) else { return nil }
            let receipt = PassiveVisualHistoryAdjacentPrefixReceipt(intervalID: interval.intervalID,
                residentSuffix: residentSuffix, prefix: prefix, residentWindowStart: residentWindowStart,
                expectedHasMore: residentWindowStart > count)
            return .init(page: page, receipt: receipt)
        }
    }

    /// - Input: immutable saved predecessor receipt and actual current/prepared local page keys.
    /// - Output: exact admission only for the original current owner/epoch and unchanged bounded page.
    /// - What: deny gaps, aliases, reordered/deduplicated rows and stale offsets
    ///   before canonical UI navigation can apply a separately prepared page.
    /// - Dependencies: exact receipt, owner and withPassiveVisualSnapshot.
    package func authorizesPassiveVisualHistoryPreparedPage(
        interval: PassiveVisualHistoryInterval, receipt: PassiveVisualHistoryAdjacentPrefixReceipt,
        currentResident: [PassiveVisualHistoryResidentKey], currentWindowStart: Int?,
        preparedPrefix: [PassiveVisualHistoryResidentKey], preparedStart: Int, preparedHasMore: Bool
    ) throws -> Bool {
        guard receipt.intervalID == interval.intervalID, currentResident == receipt.residentSuffix,
              preparedPrefix == receipt.prefix, currentWindowStart == receipt.residentWindowStart,
              preparedStart == receipt.residentWindowStart, preparedHasMore == receipt.expectedHasMore else {
            return false
        }
        let current: Bool? = try withPassiveVisualSnapshot(generation: interval.generation,
                                                            requiredStamp: interval.readStamp) { connection, _ in
            try PassiveVisualHistorySQL.ownsSession(connection, sessionID: interval.sessionID,
                projectRoot: interval.projectRoot, directory: interval.sessionDirectory)
        }
        return current == true
    }

    /// - Input: exact persisted predecessor metadata and verified resident keys.
    /// - Output: the real prefix keys only if the canonical APIs can identify every row uniquely.
    /// - What: visually independent aliases stay available in the separate viewer;
    ///   never pass equal-under-Swift-String keys into the existing canonical dictionary APIs.
    /// - Dependencies: validated metadata and canonical Set uniqueness.
    private static func passiveAdjacentKeys(_ metadata: [PassiveVisualHistorySQL.Metadata],
                                            residentSuffix: [PassiveVisualHistoryResidentKey])
        -> [PassiveVisualHistoryResidentKey]? {
        let prefix = metadata.map { PassiveVisualHistoryResidentKey(id: $0.position.id, role: $0.role) }
        let ids = (prefix + residentSuffix).map(\.id)
        guard !prefix.isEmpty, Set(ids).count == ids.count else { return nil }
        return prefix
    }

    /// - Input: an exact previously opened interval.
    /// - Output: whether its prepared connection and conservative write stamp are still current.
    /// - What: lightweight serialized stamp check only, no body/row query.
    /// - Dependencies: withPassiveVisualSnapshot.
    package func isPassiveVisualHistoryCurrent(_ interval: PassiveVisualHistoryInterval) throws -> Bool {
        let current: Bool? = try withPassiveVisualSnapshot(generation: interval.generation,
                                                            requiredStamp: interval.readStamp) { _, _ in true }
        return current == true
    }

    /// - Input: one owned stable connection snapshot and exact session owner.
    /// - Output: logical interval with precise positions and indexed row count.
    /// - What: mirror the existing last-ten structural policy, preserving
    ///   unanchored leading rows when fewer/no older user requests exist.
    /// - Dependencies: bounded position queries and ordered metadata count.
    private func passiveVisualInterval(connection: Connection, sessionID: String, projectRoot: String,
                                        directory: String, generation: DatabaseStartupReadReceipt,
                                        stamp: PassiveVisualHistoryReadStamp)
        throws -> PassiveVisualHistoryInterval? {
        guard let last = try PassiveVisualHistorySQL.positions(connection, sessionID: sessionID,
            userOnly: false, newestFirst: true, limit: 1),
              let newestAnchors = try PassiveVisualHistorySQL.positions(connection, sessionID: sessionID,
            userOnly: true, newestFirst: true, limit: 11) else { return nil }
        let anchors = Array(newestAnchors.prefix(10).reversed())
        let preceding = newestAnchors.dropFirst(10).first
        let lower: LocalDisplayHistoryPosition?
        if preceding != nil {
            lower = anchors.first
        } else {
            guard let first = try PassiveVisualHistorySQL.positions(connection, sessionID: sessionID,
                userOnly: false, newestFirst: false, limit: 1) else { return nil }
            lower = first.first
        }
        let upper = last.first
        let count: Int
        if let lower, let upper {
            guard let rowCount = try PassiveVisualHistorySQL.rangeCount(connection,
                sessionID: sessionID, lower: lower, upper: upper), rowCount >= anchors.count, rowCount > 0 else {
                return nil
            }
            count = rowCount
        } else {
            guard lower == nil, upper == nil, anchors.isEmpty else { return nil }
            count = 0
        }
        return .init(sessionID: sessionID, sessionDirectory: directory, projectRoot: projectRoot, generation: generation,
            userAnchors: anchors, precedingUser: preceding, lower: lower, upper: upper,
            rowCount: count, readStamp: stamp, intervalID: UUID())
    }

    /// - Input: immutable interval, direction and an issued exact cursor.
    /// - Output: logical ordinal and count for the adjacent keyset request.
    /// - What: no OFFSET, foreign/forged interval cursor or negative count.
    /// - Dependencies: immutable interval/cursor positions.
    private func passiveVisualPagePlan(interval: PassiveVisualHistoryInterval,
                                       direction: PassiveVisualHistoryPageDirection,
                                       cursor: PassiveVisualHistoryCursor?, rowLimit: Int) -> (start: Int, count: Int)? {
        if let cursor {
            guard cursor.intervalID == interval.intervalID,
                  (0..<interval.rowCount).contains(cursor.index),
                  let lower = interval.lower, let upper = interval.upper,
                  PassiveVisualHistorySQL.inRange(cursor.position, lower: lower, upper: upper) else { return nil }
            switch direction {
            case .older:
                let count = min(rowLimit, cursor.index)
                return (cursor.index - count, count)
            case .newer:
                let start = cursor.index + 1
                return (start, min(rowLimit, interval.rowCount - start))
            }
        }
        guard direction == .older else { return nil }
        let count = min(rowLimit, interval.rowCount)
        return (interval.rowCount - count, count)
    }

    /// - Input: prepared connection generation, optional prior epoch and pure read closure.
    /// - Output: only the closure's result from an unchanged, still prepared connection.
    /// - What: serialize same-connection reads and invalidate on observed same/
    ///   other connection writes; no long-lived SQLite read transaction.
    /// - Dependencies: SQLite deferred transaction, totalChanges, data_version.
    func withPassiveVisualSnapshot<T>(
        generation: DatabaseStartupReadReceipt, requiredStamp: PassiveVisualHistoryReadStamp? = nil,
        read: (Connection, PassiveVisualHistoryReadStamp) throws -> T?
    ) throws -> T? {
        guard let connection = db, preparedReceipt(for: connection) == generation else { return nil }
        var result: T?
        try connection.transaction(.deferred) {
            guard let initial = try PassiveVisualHistorySQL.readStamp(connection),
                  requiredStamp == nil || requiredStamp == initial else { return }
            result = try read(connection, initial)
            if try PassiveVisualHistorySQL.readStamp(connection) != initial { result = nil }
        }
        guard preparedReceipt(for: connection) == generation else { return nil }
        return result
    }
}
