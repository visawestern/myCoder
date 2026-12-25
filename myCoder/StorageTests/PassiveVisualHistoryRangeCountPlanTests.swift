import Foundation
import SQLite
import SQLite3
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Exact passive history range-count query alternatives")
struct PassiveVisualHistoryRangeCountPlanTests {
    private static let session = "chat-é"
    private static let alias = "chat-e\u{301}"

    enum Workload: String, Sendable {
        case sameWide, sameNarrow, groupedWide, groupedNarrow

        var sameTime: Bool { self == .sameWide || self == .sameNarrow }
        var narrow: Bool { self == .sameNarrow || self == .groupedNarrow }
    }

    private struct SavedKey {
        let id: String
        let session: String
        let createdAt: Int64
        let rowID: Int64

        var position: LocalDisplayHistoryPosition {
            .init(id: id, createdAt: createdAt, rowID: rowID)
        }
    }

    private struct Sample {
        let count: Int
        let steps: Int
        let plan: String
    }

    private final class ProfileCapture {
        var expandedSQL: String?
        var steps = 0
        var count = 0
    }

    @Test("Candidate matches the actual tuple count for all ordered and reversed extreme/tied positions")
    func exactInclusiveTupleParity() throws {
        let sql = try table()
        let rows = [
            SavedKey(id: "min", session: Self.session, createdAt: .min, rowID: .min),
            SavedKey(id: "min-tie", session: Self.session, createdAt: .min, rowID: -10),
            SavedKey(id: "foreign-min", session: Self.alias, createdAt: .min, rowID: -9),
            SavedKey(id: "before-zero", session: Self.session, createdAt: -1, rowID: -8),
            SavedKey(id: "é", session: Self.session, createdAt: 0, rowID: -7),
            SavedKey(id: "foreign-zero", session: Self.alias, createdAt: 0, rowID: -6),
            SavedKey(id: "e\u{301}", session: Self.session, createdAt: 0, rowID: -5),
            SavedKey(id: "zero", session: Self.session, createdAt: 0, rowID: 0),
            SavedKey(id: "above-zero", session: Self.session, createdAt: 1, rowID: 1),
            SavedKey(id: "foreign-one", session: Self.alias, createdAt: 1, rowID: 2),
            SavedKey(id: "two", session: Self.session, createdAt: 2, rowID: 3),
            SavedKey(id: "max-tie", session: Self.session, createdAt: .max, rowID: .max - 1),
            SavedKey(id: "max", session: Self.session, createdAt: .max, rowID: .max)
        ]
        for row in rows {
            try sql.run("""
                INSERT INTO messages(rowid, id, session_id, role, created_at, content)
                VALUES (?, ?, ?, 'assistant', ?, 'synthetic body')
                """, row.rowID, row.id, row.session, row.createdAt)
        }
        var boundaries = rows.map(\.position)
        boundaries.append(.init(id: "absent-before", createdAt: -2, rowID: .max))
        boundaries.append(.init(id: "absent-after", createdAt: 3, rowID: .min))
        boundaries.append(.init(id: "absent-tie", createdAt: 0, rowID: -4))
        try sql.execute("PRAGMA query_only = ON")
        let initialChanges = sql.totalChanges
        for owner in [Self.session, Self.alias] {
            for lower in boundaries {
                for upper in boundaries {
                    let expected: Int? = PassiveVisualHistorySQL.less(upper, lower) ? nil : rows.filter {
                        $0.session.utf8.elementsEqual(owner.utf8)
                            && PassiveVisualHistorySQL.inRange($0.position, lower: lower, upper: upper)
                    }.count
                    let old = try PassiveVisualHistorySQL.rangeCount(sql, sessionID: owner, lower: lower, upper: upper)
                    let candidate = try candidateCount(sql, sessionID: owner, lower: lower, upper: upper)
                    #expect(old == expected)
                    #expect(candidate == expected)
                }
            }
        }
        #expect(sql.totalChanges == initialChanges)

        // SQLite INTEGER affinity can retain fractional REAL and nonnumeric
        // TEXT/BLOB. The count's existing tuple ordering must not change.
        try sql.execute("PRAGMA query_only = OFF")
        try sql.run("INSERT INTO messages(rowid,id,session_id,role,created_at,content) VALUES (4,'fraction',?,'assistant',0.5,'body')", Self.session)
        try sql.run("INSERT INTO messages(rowid,id,session_id,role,created_at,content) VALUES (5,'invalid-text',?,'assistant','bad','body')", Self.session)
        try sql.run("INSERT INTO messages(rowid,id,session_id,role,created_at,content) VALUES (6,'invalid-blob',?,'assistant',X'01','body')", Self.session)
        try sql.run("INSERT INTO messages(rowid,id,session_id,role,created_at,content) VALUES (7,'blob-session',CAST(? AS BLOB),'assistant',0,'body')", Self.session)
        try sql.execute("PRAGMA query_only = ON")
        let before = try #require(rows.first { $0.id == "before-zero" }?.position)
        let after = try #require(rows.first { $0.id == "above-zero" }?.position)
        let old = try PassiveVisualHistorySQL.rangeCount(sql, sessionID: Self.session, lower: before, upper: after)
        let candidate = try candidateCount(sql, sessionID: Self.session, lower: before, upper: after)
        #expect(old == 6)
        #expect(candidate == old)
        let widest = try #require(rows.first?.position)
        let latest = try #require(rows.last?.position)
        let oldWide = try PassiveVisualHistorySQL.rangeCount(sql, sessionID: Self.session, lower: widest, upper: latest)
        let newWide = try candidateCount(sql, sessionID: Self.session, lower: widest, upper: latest)
        let validTargetCount = rows.filter { $0.session.utf8.elementsEqual(Self.session.utf8) }.count
        #expect(oldWide == validTargetCount + 1)
        #expect(newWide == oldWide)
        let zeroLow = LocalDisplayHistoryPosition(id: "zero-low", createdAt: 0, rowID: .min)
        let zeroHigh = LocalDisplayHistoryPosition(id: "zero-high", createdAt: 0, rowID: .max)
        let oldZero = try PassiveVisualHistorySQL.rangeCount(sql, sessionID: Self.session, lower: zeroLow, upper: zeroHigh)
        let newZero = try candidateCount(sql, sessionID: Self.session, lower: zeroLow, upper: zeroHigh)
        #expect(oldZero == 3)
        #expect(newZero == oldZero)
    }

    @Test("Actual source range count versus split index ranges, without forced planner",
          arguments: [4_000, 40_000], [Workload.sameWide, .sameNarrow, .groupedWide, .groupedNarrow])
    func rangeCountVM(rowCount: Int, workload: Workload) throws {
        let sql = try table()
        let time = workload.sameTime ? "42" : "42 + n / 4"
        // Interleaved rowids of the exact and canonically equivalent foreign
        // session share timestamps, but must never enter the selected count.
        try sql.run("""
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM sequence WHERE n < ?)
            INSERT INTO messages(rowid,id,session_id,role,created_at,content)
            SELECT 2*n,'target-' || n,?,'assistant',\(time),'synthetic body' FROM sequence ORDER BY n
            """, Int64(rowCount), Self.session)
        try sql.run("""
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM sequence WHERE n < ?)
            INSERT INTO messages(rowid,id,session_id,role,created_at,content)
            SELECT 2*n-1,'foreign-' || n,?,'assistant',\(time),'foreign body' FROM sequence ORDER BY n
            """, Int64(rowCount), Self.alias)
        try sql.execute("PRAGMA query_only = ON")
        let initialChanges = sql.totalChanges
        let first = workload.narrow ? rowCount - 50 : 3
        let last = workload.narrow ? rowCount - 1 : rowCount
        func position(_ n: Int) -> LocalDisplayHistoryPosition {
            .init(id: "target-\(n)", createdAt: Int64(workload.sameTime ? 42 : 42 + n / 4), rowID: Int64(2*n))
        }
        let lower = position(first), upper = position(last)
        let old = try profile(sql) {
            try PassiveVisualHistorySQL.rangeCount(sql, sessionID: Self.session, lower: lower, upper: upper)
        }
        let new = try profile(sql) {
            try candidateCount(sql, sessionID: Self.session, lower: lower, upper: upper)
        }
        #expect(old.count == last - first + 1)
        #expect(new.count == old.count)
        #expect(old.steps > 0 && new.steps > 0)
        #expect(new.plan.contains("SEARCH"))
        #expect(new.plan.contains("fixture_session_created"))
        #expect(!new.plan.contains("SCAN messages"))
        #expect(sql.totalChanges == initialChanges)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        print("passive-range-count rows=\(rowCount) workload=\(workload.rawValue) count=\(old.count)"
            + " vm=\(old.steps)->\(new.steps) old_plan=\(old.plan) new_plan=\(new.plan)")
    }

    /// - Input: the same ordered persisted tuple boundary and exact owner as
    ///   the existing rangeCount. Test-only SQL candidate.
    /// - Output: exact original inclusive count or nil for reversed bounds.
    /// - What: isolate same-second rowid ranges from the strict middle
    ///   timestamp range, each disjoint and naturally indexable.
    /// - Dependencies: existing range guard, SQLite scalar and integer conversion.
    private func candidateCount(_ sql: Connection, sessionID: String,
                                lower: LocalDisplayHistoryPosition, upper: LocalDisplayHistoryPosition) throws -> Int? {
        guard PassiveVisualHistorySQL.inRange(lower, lower: lower, upper: upper) else { return nil }
        let value: Binding?
        if lower.createdAt == upper.createdAt {
            value = try sql.scalar("""
                SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                AND created_at = ? AND rowid >= ? AND rowid <= ?
                """, [sessionID, lower.createdAt, lower.rowID, upper.rowID])
        } else {
            value = try sql.scalar("""
                SELECT
                  (SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                   AND created_at = ? AND rowid >= ?)
                + (SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                   AND created_at > ? AND created_at < ?)
                + (SELECT COUNT(*) FROM messages WHERE session_id = ? COLLATE BINARY
                   AND created_at = ? AND rowid <= ?)
                """, [sessionID, lower.createdAt, lower.rowID,
                      sessionID, lower.createdAt, upper.createdAt,
                      sessionID, upper.createdAt, upper.rowID])
        }
        guard let count = value as? Int64, count >= 0 else { return nil }
        return Int(exactly: count)
    }

    private func table() throws -> Connection {
        let sql = try Connection(.inMemory)
        try sql.execute("""
            CREATE TABLE messages (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL,
                role TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                content TEXT NOT NULL
            );
            CREATE INDEX fixture_session ON messages(session_id);
            CREATE INDEX fixture_created ON messages(created_at);
            CREATE INDEX fixture_session_created ON messages(session_id, created_at);
            CREATE INDEX fixture_user_created ON messages(session_id, created_at) WHERE role = 'user' COLLATE BINARY;
            """)
        return sql
    }

    /// - Input: isolated connection and one actual executed count statement.
    /// - Output: scalar result, actual SQLite VM instructions, natural plan.
    /// - What: no SQL replacement, forced index or payload projection.
    /// - Dependencies: SQLite PROFILE and exact expanded synthetic statement.
    private func profile(_ sql: Connection, read: () throws -> Int?) throws -> Sample {
        let capture = ProfileCapture()
        let context = Unmanaged.passUnretained(capture).toOpaque()
        let status = sqlite3_trace_v2(sql.handle, UInt32(SQLITE_TRACE_PROFILE), {
            _, context, statement, _ in
            guard let context, let statement else { return 0 }
            let capture = Unmanaged<ProfileCapture>.fromOpaque(context).takeUnretainedValue()
            let handle = OpaquePointer(statement)
            capture.count += 1
            capture.steps = Int(sqlite3_stmt_status(handle, SQLITE_STMTSTATUS_VM_STEP, 0))
            if let expanded = sqlite3_expanded_sql(handle) {
                capture.expandedSQL = String(cString: expanded)
                sqlite3_free(expanded)
            }
            return 0
        }, context)
        let result: Int?
        do {
            defer { _ = sqlite3_trace_v2(sql.handle, 0, nil, nil) }
            try #require(status == SQLITE_OK)
            result = try read()
        }
        try #require(capture.count == 1)
        let exact = try #require(capture.expandedSQL)
        let rows = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + exact))
        let plan = rows.compactMap { row in row.count == 4 ? row[3] as? String : nil }.joined(separator: " | ")
        return .init(count: try #require(result), steps: capture.steps, plan: plan)
    }
}
