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
        cursor: PassiveVisualHistoryCursor? = nil, rowLimit: Int = 20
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
                    lower: lower, upper: upper, direction: direction, cursor: cursor, count: plan.count),
                metadata.count == plan.count else { return nil }
            return try PassiveVisualHistorySQL.materialize(connection, interval: interval, metadata: metadata,
                                                            startIndex: plan.start, direction: direction)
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
    private func withPassiveVisualSnapshot<T>(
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
