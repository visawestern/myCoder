import Foundation
import SQLite
import SQLite3
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Isolated latest-ten partial-index write and storage cost")
struct PassiveLatestTenAnchorIndexCostTests {
    enum Pattern: String, Sendable {
        case mixed, longReply

        var seedUserPredicate: String {
            switch self {
            case .mixed: return "n % 5 = 1"
            case .longReply: return "n <= 12"
            }
        }

        func role(at index: Int) -> String {
            switch self {
            case .mixed: return index % 5 == 0 ? "user" : "assistant"
            case .longReply: return index == 0 ? "user" : "assistant"
            }
        }
    }

    private static let sessionID = "00000000-0000-0000-0001-000000000001"
    private static let batchSize = 300

    private struct Costs {
        let buildMS: Double
        let seedExtraBytes: Int64
        let afterExtraBytes: Int64
        let plainInsertMS: Double
        let indexedInsertMS: Double
        let plainUpdateMS: Double
        let indexedUpdateMS: Double
        let plainInsertSteps: Int64
        let indexedInsertSteps: Int64
        let plainUpdateSteps: Int64
        let indexedUpdateSteps: Int64
    }

    private final class ProfileCounter {
        var steps: Int64 = 0
        var statements = 0
    }

    @Test("Ordinary mixed and long-reply histories retain exact query parity; report index cost",
          arguments: [4_000, 40_000], [Pattern.mixed, Pattern.longReply])
    func partialIndexCosts(rowCount: Int, pattern: Pattern) throws {
        var samples: [Costs] = []
        // Fresh identical stores for each paired sample, with the timing order
        // alternated. No database manager, file path, FTS, session/usage writes,
        // app logger or profile access is involved in this benchmark.
        for pair in 0..<3 {
            samples.append(try measurePair(rowCount: rowCount, pattern: pattern, indexedFirst: pair % 2 == 1))
        }
        report(samples, rowCount: rowCount, pattern: pattern)
    }

    private func measurePair(rowCount: Int, pattern: Pattern, indexedFirst: Bool) throws -> Costs {
        let plain = try fixture(rowCount: rowCount, pattern: pattern)
        let indexed = try fixture(rowCount: rowCount, pattern: pattern)
        let plainSeedBytes = try usedBytes(plain)
        let seedBytes = try usedBytes(indexed)
        try #require(plainSeedBytes == seedBytes)
        let buildMS = try milliseconds {
            try indexed.execute("""
                CREATE INDEX fixture_user_created ON messages(session_id, created_at)
                WHERE role = 'user' COLLATE BINARY
                """)
        }
        let extraSeed = try usedBytes(indexed) - seedBytes
        #expect(extraSeed > 0)
        try assertQueryParity(plain, indexed)

        let first = indexedFirst ? indexed : plain
        let second = indexedFirst ? plain : indexed
        let firstInsert = try milliseconds { try saveBatch(first, start: rowCount, pattern: pattern, inserting: true) }
        let secondInsert = try milliseconds { try saveBatch(second, start: rowCount, pattern: pattern, inserting: true) }
        let firstUpdate = try milliseconds { try saveBatch(first, start: rowCount, pattern: pattern, inserting: false) }
        let secondUpdate = try milliseconds { try saveBatch(second, start: rowCount, pattern: pattern, inserting: false) }
        // The second batch is separately profiled, never included in the
        // uninstrumented write timing above.
        let next = rowCount + Self.batchSize
        let plainInsertSteps = try vmSteps(plain) { try saveBatch(plain, start: next, pattern: pattern, inserting: true) }
        let indexedInsertSteps = try vmSteps(indexed) { try saveBatch(indexed, start: next, pattern: pattern, inserting: true) }
        let plainUpdateSteps = try vmSteps(plain) { try saveBatch(plain, start: next, pattern: pattern, inserting: false) }
        let indexedUpdateSteps = try vmSteps(indexed) { try saveBatch(indexed, start: next, pattern: pattern, inserting: false) }
        try assertQueryParity(plain, indexed)
        let finalCount = try plain.scalar("SELECT COUNT(*) FROM messages") as? Int64
        try #require(finalCount == Int64(rowCount + 2 * Self.batchSize))
        let extraAfter = try usedBytes(indexed) - usedBytes(plain)
        // A role transition also has to update partial membership and keep
        // exactly the original rowid/created_at order. Outside timed batches.
        try checkMembershipChange(plain, indexed, number: next + 1)
        return .init(buildMS: buildMS, seedExtraBytes: extraSeed, afterExtraBytes: extraAfter,
            plainInsertMS: indexedFirst ? secondInsert : firstInsert,
            indexedInsertMS: indexedFirst ? firstInsert : secondInsert,
            plainUpdateMS: indexedFirst ? secondUpdate : firstUpdate,
            indexedUpdateMS: indexedFirst ? firstUpdate : secondUpdate,
            plainInsertSteps: plainInsertSteps, indexedInsertSteps: indexedInsertSteps,
            plainUpdateSteps: plainUpdateSteps, indexedUpdateSteps: indexedUpdateSteps)
    }

    private func fixture(rowCount: Int, pattern: Pattern) throws -> Connection {
        let sql = try Connection(.inMemory)
        try sql.execute("""
            CREATE TABLE messages (
                id TEXT PRIMARY KEY NOT NULL,
                session_id TEXT NOT NULL,
                role TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                content TEXT NOT NULL,
                is_finished INTEGER NOT NULL DEFAULT 1
            );
            CREATE INDEX fixture_session ON messages(session_id);
            CREATE INDEX fixture_created ON messages(created_at);
            CREATE INDEX fixture_session_created ON messages(session_id, created_at);
            """)
        try sql.run("""
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM sequence WHERE n < ?)
            INSERT INTO messages(id, session_id, role, created_at, content)
            SELECT printf('00000000-0000-0000-0000-%012d', n), ?,
                   CASE WHEN \(pattern.seedUserPredicate) THEN 'user' ELSE 'assistant' END,
                   42 + n / 4, ? FROM sequence ORDER BY n
            """, Int64(rowCount), Self.sessionID, String(repeating: "a", count: 128))
        return sql
    }

    private func id(_ number: Int) -> String {
        String(format: "00000000-0000-0000-0000-%012lld", Int64(number))
    }

    /// - Input: one fixture and an exact batch of unique or existing IDs.
    /// - Output: only the same UPDATE-or-INSERT table operations in each arm.
    /// - What: model the existing normal save's unconditional role setter,
    ///   same-owner UPDATE first, then INSERT on a miss. No app FTS/session or
    ///   message-context operations and no disk fsync included.
    /// - Dependencies: dedicated SQLite in-memory connection and one transaction.
    private func saveBatch(_ sql: Connection, start: Int, pattern: Pattern, inserting: Bool) throws {
        let content = String(repeating: inserting ? "b" : "c", count: 128)
        let finished: Int64 = inserting ? 0 : 1
        try sql.transaction(.deferred) {
            for index in 0..<Self.batchSize {
                let number = start + index + 1
                let messageID = id(number)
                let role = pattern.role(at: index)
                try sql.run("""
                    UPDATE messages SET role = ?, content = ?, is_finished = ?
                    WHERE id = ? AND session_id = ?
                    """, role, content, finished, messageID, Self.sessionID)
                let updated = sql.changes
                guard updated == (inserting ? 0 : 1) else { throw FixtureError.unexpectedWrite }
                if updated == 0 {
                    try sql.run("""
                        INSERT INTO messages(id, session_id, role, created_at, content, is_finished)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """, messageID, Self.sessionID, role, Int64(42 + number / 4), content, finished)
                }
            }
        }
    }

    private enum FixtureError: Error { case unexpectedWrite }

    private func milliseconds(_ body: () throws -> Void) rethrows -> Double {
        let start = ContinuousClock.now
        try body()
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    /// - Input: one local SQLite connection after its completed transaction.
    /// - Output: used SQLite page bytes (allocated pages minus free pages).
    /// - What: quantify page allocation, not actual file size, WAL or RSS.
    /// - Dependencies: PRAGMA page_count, freelist_count and page_size.
    private func usedBytes(_ sql: Connection) throws -> Int64 {
        let pageCount = try sql.scalar("PRAGMA page_count") as? Int64
        let freeCount = try sql.scalar("PRAGMA freelist_count") as? Int64
        let pageSize = try sql.scalar("PRAGMA page_size") as? Int64
        let pages = try #require(pageCount)
        let free = try #require(freeCount)
        let size = try #require(pageSize)
        return (pages - free) * size
    }

    /// - Input: the isolated local writer and one actual synchronous batch.
    /// - Output: executed SQLite VM instructions, including BEGIN/COMMIT.
    /// - What: no timing claim from the instrumented arm.
    /// - Dependencies: SQLite PROFILE hook on this one connection.
    private func vmSteps(_ sql: Connection, _ body: () throws -> Void) throws -> Int64 {
        let counter = ProfileCounter()
        let context = Unmanaged.passUnretained(counter).toOpaque()
        let status = sqlite3_trace_v2(sql.handle, UInt32(SQLITE_TRACE_PROFILE), {
            _, context, statement, _ in
            guard let context, let statement else { return 0 }
            let counter = Unmanaged<ProfileCounter>.fromOpaque(context).takeUnretainedValue()
            counter.statements += 1
            counter.steps += Int64(sqlite3_stmt_status(OpaquePointer(statement), SQLITE_STMTSTATUS_VM_STEP, 0))
            return 0
        }, context)
        defer { withExtendedLifetime(counter) { _ = sqlite3_trace_v2(sql.handle, 0, nil, nil) } }
        try #require(status == SQLITE_OK)
        try body()
        let executedBatch = counter.statements >= Self.batchSize
        let positiveInstructionCount = counter.steps > 0
        try #require(executedBatch)
        try #require(positiveInstructionCount)
        return counter.steps
    }

    private func assertQueryParity(_ plain: Connection, _ indexed: Connection) throws {
        for userOnly in [false, true] {
            for newestFirst in [false, true] {
                let a = try PassiveVisualHistorySQL.positions(plain, sessionID: Self.sessionID,
                    userOnly: userOnly, newestFirst: newestFirst, limit: 11)
                let b = try PassiveVisualHistorySQL.positions(indexed, sessionID: Self.sessionID,
                    userOnly: userOnly, newestFirst: newestFirst, limit: 11)
                try assertExactPositions(a, b)
            }
        }
        let a = try PassiveVisualHistorySQL.residentTail(plain, sessionID: Self.sessionID, count: 60)
        let b = try PassiveVisualHistorySQL.residentTail(indexed, sessionID: Self.sessionID, count: 60)
        let plainTail = try #require(a)
        let indexedTail = try #require(b)
        #expect(plainTail.map(\.key) == indexedTail.map(\.key))
        try assertExactPositions(plainTail.map(\.position), indexedTail.map(\.position))
        let lower = try #require(plainTail.first?.position)
        let upper = try #require(plainTail.last?.position)
        let plainRange = try PassiveVisualHistorySQL.rangeCount(plain, sessionID: Self.sessionID, lower: lower, upper: upper)
        let indexedRange = try PassiveVisualHistorySQL.rangeCount(indexed, sessionID: Self.sessionID, lower: lower, upper: upper)
        #expect(plainRange == 60 && plainRange == indexedRange)
        let plainTotal = try PassiveVisualHistorySQL.absoluteCount(plain, sessionID: Self.sessionID)
        let indexedTotal = try PassiveVisualHistorySQL.absoluteCount(indexed, sessionID: Self.sessionID)
        #expect(plainTotal != nil && plainTotal == indexedTotal)
    }

    private func assertExactPositions(_ a: [LocalDisplayHistoryPosition]?, _ b: [LocalDisplayHistoryPosition]?) throws {
        let plain = try #require(a)
        let indexed = try #require(b)
        #expect(plain.count == indexed.count)
        #expect(zip(plain, indexed).allSatisfy { PassiveVisualHistorySQL.exactPosition($0.0, $0.1) })
    }

    private func checkMembershipChange(_ plain: Connection, _ indexed: Connection, number: Int) throws {
        for sql in [plain, indexed] {
            try sql.run("UPDATE messages SET role = 'assistant' WHERE id = ? AND session_id = ?",
                        id(number), Self.sessionID)
            try #require(sql.changes == 1)
            try sql.run("UPDATE messages SET role = 'user' WHERE id = ? AND session_id = ?",
                        id(number + 1), Self.sessionID)
            try #require(sql.changes == 1)
        }
        try assertQueryParity(plain, indexed)
    }

    private func report(_ samples: [Costs], rowCount: Int, pattern: Pattern) {
        func median<T: Comparable>(_ key: KeyPath<Costs, T>) -> T {
            samples.map { $0[keyPath: key] }.sorted()[samples.count / 2]
        }
        print("latest-ten-index-cost rows=\(rowCount) pattern=\(pattern.rawValue) pairs=\(samples.count) batch=\(Self.batchSize)"
            + " build_ms=\(median(\.buildMS)) extra_seed_used_bytes=\(median(\.seedExtraBytes))"
            + " extra_after_used_bytes=\(median(\.afterExtraBytes))"
            + " insert_ms_plain=\(median(\.plainInsertMS)) partial=\(median(\.indexedInsertMS))"
            + " update_ms_plain=\(median(\.plainUpdateMS)) partial=\(median(\.indexedUpdateMS))"
            + " insert_vm_plain=\(median(\.plainInsertSteps)) partial=\(median(\.indexedInsertSteps))"
            + " update_vm_plain=\(median(\.plainUpdateSteps)) partial=\(median(\.indexedUpdateSteps))")
    }
}
