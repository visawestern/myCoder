import Foundation
import SQLite
import SQLite3
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Latest-ten anchor query cost in isolated SQLite")
struct PassiveLatestTenAnchorQueryPlanTests {
    @Test("Actual last-eleven anchor query preserves exact same-second order with a role index",
          arguments: [4_000, 40_000])
    func actualAnchorQueryPlan(rowCount: Int) throws {
        let sql = try fixture(rowCount: rowCount)
        let baseline = try readAnchors(sql)
        try assertExpected(baseline)

        // These are independent candidate indexes in a synthetic in-memory
        // table, not a schema migration or a production index recommendation.
        try sql.execute("CREATE INDEX fixture_role_created ON messages(session_id, role, created_at)")
        let role = try readAnchors(sql)
        try assertExpected(role)
        try sql.execute("DROP INDEX fixture_role_created")

        try sql.execute("""
            CREATE INDEX fixture_user_created ON messages(session_id, created_at)
            WHERE role = 'user' COLLATE BINARY
            """)
        let partial = try readAnchors(sql)
        try assertExpected(partial)
        try sql.execute("DROP INDEX fixture_user_created")

        report("current", sample: baseline, rowCount: rowCount)
        report("role", sample: role, rowCount: rowCount)
        report("partial", sample: partial, rowCount: rowCount)

        // Do not force INDEXED BY or reload the payload. The real query planner
        // must be able to use the role index with the existing total order.
        #expect(baseline.plan.contains("fixture_session_created"))
        #expect(role.plan.contains("fixture_role_created"))
        #expect(!role.plan.contains("TEMP B-TREE"))
        #expect(role.vmSteps < baseline.vmSteps / 10)
        // Report the natural partial plan as well; a version-specific planner
        // may keep the original index rather than choose this smaller one.
        if partial.plan.contains("fixture_user_created") {
            #expect(!partial.plan.contains("TEMP B-TREE"))
            #expect(partial.vmSteps < baseline.vmSteps / 10)
        }
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == Int64(rowCount + 11))
    }

    private struct Sample {
        let positions: [LocalDisplayHistoryPosition]
        let vmSteps: Int
        let plan: String
    }

    private final class ProfileCapture {
        var expandedSQL: String?
        var vmSteps: Int = 0
        var count: Int = 0
    }

    /// - Input: dedicated in-memory connection; no other thread uses it.
    /// - Output: actual query result, its statement VM instructions and planner.
    /// - What: profile the real prepared production helper via SQLite's
    ///   PROFILE hook, rather than explaining or timing a rewritten query.
    /// - Dependencies: SQLite system trace and PassiveVisualHistorySQL.positions.
    private func readAnchors(_ sql: Connection) throws -> Sample {
        let capture = ProfileCapture()
        let context = Unmanaged.passUnretained(capture).toOpaque()
        let status = sqlite3_trace_v2(sql.handle, UInt32(SQLITE_TRACE_PROFILE), {
            _, context, statement, _ in
            guard let context, let statement else { return 0 }
            let capture = Unmanaged<ProfileCapture>.fromOpaque(context).takeUnretainedValue()
            let handle = OpaquePointer(statement)
            capture.count += 1
            capture.vmSteps = Int(sqlite3_stmt_status(handle, SQLITE_STMTSTATUS_VM_STEP, 0))
            if let expanded = sqlite3_expanded_sql(handle) {
                capture.expandedSQL = String(cString: expanded)
                sqlite3_free(expanded)
            }
            return 0
        }, context)
        let positions: [LocalDisplayHistoryPosition]?
        do {
            defer { _ = sqlite3_trace_v2(sql.handle, 0, nil, nil) }
            try #require(status == SQLITE_OK)
            positions = try PassiveVisualHistorySQL.positions(
                sql, sessionID: "fixture", userOnly: true, newestFirst: true, limit: 11)
        }
        try #require(capture.count == 1)
        let statement = try #require(capture.expandedSQL)
        let rows = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + statement))
        let details = rows.compactMap { row in row.count == 4 ? row[3] as? String : nil }
        #expect(!details.isEmpty)
        return .init(positions: try #require(positions), vmSteps: capture.vmSteps,
                     plan: details.joined(separator: " | "))
    }

    private func assertExpected(_ sample: Sample) throws {
        let expected = Array((2...12).reversed())
        try #require(sample.positions.count == expected.count)
        for (actual, number) in zip(sample.positions, expected) {
            #expect(actual.id.utf8.elementsEqual("anchor-\(number)".utf8))
            #expect(actual.createdAt == 42 && actual.rowID == Int64(number))
        }
        #expect(sample.vmSteps > 0)
        #expect(sample.plan.contains("SEARCH"))
    }

    private func report(_ name: String, sample: Sample, rowCount: Int) {
        print("latest-ten-anchor-plan rows=\(rowCount) index=\(name) steps=\(sample.vmSteps) \(sample.plan)")
    }

    /// - Input: 4,000 or 40,000 target history rows plus foreign controls.
    /// - Output: standalone SQLite rowid table matching relevant source
    ///   columns and current indexes, with one pathological long reply.
    /// - What: arbitrary body bytes are never projected by the anchor read;
    ///   every target and foreign row has the same persisted timestamp.
    /// - Dependencies: SQLite inMemory only; no application DB/profile.
    private func fixture(rowCount: Int) throws -> Connection {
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
            """)
        try sql.run("""
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM sequence WHERE n < ?)
            INSERT INTO messages(id, session_id, role, created_at, content)
            SELECT CASE WHEN n <= 12 THEN 'anchor-' || n ELSE 'reply-' || n END,
                   'fixture', CASE WHEN n <= 12 THEN 'user' ELSE 'assistant' END, 42,
                   CAST(X'ff' AS TEXT)
            FROM sequence ORDER BY n
            """, Int64(rowCount))
        try sql.execute("""
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM sequence WHERE n < 11)
            INSERT INTO messages(id, session_id, role, created_at, content)
            SELECT 'foreign-' || n, 'foreign', 'user', 42, '' FROM sequence ORDER BY n
            """)
        return sql
    }
}
