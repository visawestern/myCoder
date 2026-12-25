import Foundation
import SQLite
import SQLite3
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Actual complete passive visual-history interval cost")
struct PassiveVisualHistoryIntervalCostTests {
    enum Pattern: String, Sendable {
        case mixed, longReply

        var userPredicate: String {
            switch self {
            case .mixed: return "n % 5 = 1"
            case .longReply: return "n <= 12"
            }
        }

        var timestampSQL: String {
            switch self {
            case .mixed: return "42 + n / 4"
            case .longReply: return "42"
            }
        }

        func timestamp(_ number: Int) -> Int64 {
            Int64(self == .mixed ? 42 + number / 4 : 42)
        }
    }

    private static let sessionID = "fixture-chat"
    private static let root = "/fixture"
    private static let directory = "/fixture/subdir"
    private static let indexName = "messages_passive_user_anchor_order"

    private struct Fixture {
        let manager: DatabaseManager
        let sql: Connection
        let generation: DatabaseStartupReadReceipt
    }

    private struct Position: Equatable {
        let id: Data
        let createdAt: Int64
        let rowID: Int64

        init(_ position: LocalDisplayHistoryPosition) {
            id = Data(position.id.utf8)
            createdAt = position.createdAt
            rowID = position.rowID
        }

        init(number: Int, pattern: Pattern) {
            id = Data("target-\(number)".utf8)
            createdAt = pattern.timestamp(number)
            rowID = Int64(number)
        }
    }

    private enum StatementClass: String, CaseIterable, Hashable {
        case transaction, stamp, owner, endpoint, anchors, rangeCount, unknown
    }

    private final class ProfileCapture {
        var steps: [StatementClass: Int64] = [:]
        var counts: [StatementClass: Int] = [:]
        var projectedForbiddenPayload = false

        func record(_ statement: OpaquePointer) {
            let raw = sqlite3_sql(statement).map { String(cString: $0) } ?? ""
            let sql = raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            // No expanded SQL, body strings or bound owners are retained.
            if ["content", "reasoning", "message_parts", "metadata", "select *"]
                .contains(where: { sql.contains($0) }) {
                projectedForbiddenPayload = true
            }

            let kind: StatementClass
            if sql.hasPrefix("begin") || sql.hasPrefix("commit") || sql.hasPrefix("rollback") {
                kind = .transaction
            } else if sql.contains("pragma main.data_version") {
                kind = .stamp
            } else if sql.contains("from sessions s") {
                kind = .owner
            } else if sql.contains("count(*) from messages") {
                kind = .rangeCount
            } else if sql.contains("from messages where session_id") && sql.contains("role = 'user'") {
                kind = .anchors
            } else if sql.contains("from messages where session_id") {
                kind = .endpoint
            } else {
                kind = .unknown
            }
            counts[kind, default: 0] += 1
            steps[kind, default: 0] += Int64(sqlite3_stmt_status(statement, SQLITE_STMTSTATUS_VM_STEP, 0))
        }

        var total: Int64 { steps.values.reduce(0, +) }
    }

    @Test("Measure the real metadata-only opening, not only its anchor SELECT",
          arguments: [4_000, 40_000], [Pattern.mixed, Pattern.longReply])
    func actualFullIntervalCost(rowCount: Int, pattern: Pattern) throws {
        let baseline = try fixture(rowCount: rowCount, pattern: pattern, indexed: false)
        let indexed = try fixture(rowCount: rowCount, pattern: pattern, indexed: true)
        let plainChanges = baseline.sql.totalChanges
        let indexChanges = indexed.sql.totalChanges
        try assertExpected(open(baseline), fixture: baseline, rowCount: rowCount, pattern: pattern)
        try assertExpected(open(indexed), fixture: indexed, rowCount: rowCount, pattern: pattern)

        var plainTimes: [Double] = [], indexTimes: [Double] = []
        // Actual metadata reads only, both caches already warm. Alternate the
        // ordering of the paired reads, with no profile hook in the timings.
        for pair in 0..<7 {
            if pair % 2 == 0 {
                plainTimes.append(try timedOpen(baseline, rowCount: rowCount, pattern: pattern))
                indexTimes.append(try timedOpen(indexed, rowCount: rowCount, pattern: pattern))
            } else {
                indexTimes.append(try timedOpen(indexed, rowCount: rowCount, pattern: pattern))
                plainTimes.append(try timedOpen(baseline, rowCount: rowCount, pattern: pattern))
            }
        }
        let plainProfile = try profileOpening(baseline, rowCount: rowCount, pattern: pattern)
        let indexProfile = try profileOpening(indexed, rowCount: rowCount, pattern: pattern)
        try assertProfile(plainProfile)
        try assertProfile(indexProfile)
        // The count and owner statements have not changed; measure the full
        // actual query workload even when that tail count dominates.
        #expect(plainProfile.steps[.rangeCount] == indexProfile.steps[.rangeCount])
        if pattern == .longReply {
            let plainAnchors = try #require(plainProfile.steps[.anchors])
            let indexedAnchors = try #require(indexProfile.steps[.anchors])
            #expect(indexedAnchors < plainAnchors / 10)
        }
        #expect(baseline.sql.totalChanges == plainChanges)
        #expect(indexed.sql.totalChanges == indexChanges)
        #expect(try baseline.sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(try indexed.sql.scalar("PRAGMA query_only") as? Int64 == 1)
        report(rowCount: rowCount, pattern: pattern, plainTimes: plainTimes, indexTimes: indexTimes,
               plain: plainProfile, indexed: indexProfile)
    }

    private func fixture(rowCount: Int, pattern: Pattern, indexed: Bool) throws -> Fixture {
        let manager = DatabaseManager.createInMemory()
        let sql = try #require(manager.db)
        try #require(manager.isInMemory)
        let generation = try #require(manager.startupReadReceipt)
        try manager.insertProject(id: "fixture-project", name: "Fixture", path: Self.root)
        try manager.insertSession(id: Self.sessionID, projectId: "fixture-project", title: "Saved", directory: Self.directory)
        try manager.insertSession(id: "foreign-chat", projectId: "fixture-project", title: "Foreign", directory: Self.directory)
        // FTS and existing table schema remain those of the actual prepared
        // manager. Synthetic saved rows are seeded before measurement.
        try sql.run("""
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM sequence WHERE n < ?)
            INSERT INTO messages(id, session_id, role, created_at, content, is_finished)
            SELECT 'target-' || n, ?, CASE WHEN \(pattern.userPredicate) THEN 'user' ELSE 'assistant' END,
                   \(pattern.timestampSQL), 'synthetic saved body', CASE WHEN n = ? THEN 0 ELSE 1 END
            FROM sequence ORDER BY n
            """, Int64(rowCount), Self.sessionID, Int64(rowCount))
        try sql.execute("""
            WITH RECURSIVE sequence(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM sequence WHERE n < 11)
            INSERT INTO messages(id, session_id, role, created_at, content)
            SELECT 'foreign-' || n, 'foreign-chat', 'user', 999999, 'foreign body'
            FROM sequence ORDER BY n
            """)
        let installed = try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE type = 'index' AND name = ?", Self.indexName) as? Int64
        try #require(installed == 1)
        // Remove only the optional index in the isolated baseline to compare
        // the exact same production source method, not a rewritten SQL query.
        if !indexed { try sql.execute("DROP INDEX " + Self.indexName) }
        try sql.execute("PRAGMA query_only = ON")
        let fixture = Fixture(manager: manager, sql: sql, generation: generation)
        let differentRoot = try manager.openPassiveVisualHistory(sessionID: Self.sessionID, projectRoot: "/other",
            sessionDirectory: Self.directory, expectedGeneration: generation)
        let differentDirectory = try manager.openPassiveVisualHistory(sessionID: Self.sessionID, projectRoot: Self.root,
            sessionDirectory: "/other", expectedGeneration: generation)
        #expect(differentRoot == nil)
        #expect(differentDirectory == nil)
        return fixture
    }

    private func open(_ fixture: Fixture) throws -> PassiveVisualHistoryInterval {
        let result = try fixture.manager.openPassiveVisualHistory(sessionID: Self.sessionID, projectRoot: Self.root,
            sessionDirectory: Self.directory, expectedGeneration: fixture.generation)
        return try #require(result)
    }

    private func timedOpen(_ fixture: Fixture, rowCount: Int, pattern: Pattern) throws -> Double {
        let start = ContinuousClock.now
        let result = try fixture.manager.openPassiveVisualHistory(sessionID: Self.sessionID, projectRoot: Self.root,
            sessionDirectory: Self.directory, expectedGeneration: fixture.generation)
        let elapsed = start.duration(to: .now).components
        let interval = try #require(result)
        try assertExpected(interval, fixture: fixture, rowCount: rowCount, pattern: pattern)
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    private func assertExpected(_ interval: PassiveVisualHistoryInterval, fixture: Fixture,
                                rowCount: Int, pattern: Pattern) throws {
        let lastUser = pattern == .mixed ? (rowCount - 1) / 5 * 5 + 1 : 12
        let spacing = pattern == .mixed ? 5 : 1
        let lower = lastUser - 9 * spacing
        let expected = (0..<10).map { Position(number: lower + $0 * spacing, pattern: pattern) }
        #expect(interval.generation == fixture.generation)
        #expect(interval.sessionID.utf8.elementsEqual(Self.sessionID.utf8))
        #expect(interval.projectRoot.utf8.elementsEqual(Self.root.utf8))
        #expect(interval.sessionDirectory.utf8.elementsEqual(Self.directory.utf8))
        #expect(interval.userAnchors.map(Position.init) == expected)
        #expect(interval.precedingUser.map(Position.init) == Position(number: lower - spacing, pattern: pattern))
        #expect(interval.lower.map(Position.init) == Position(number: lower, pattern: pattern))
        #expect(interval.upper.map(Position.init) == Position(number: rowCount, pattern: pattern))
        #expect(interval.rowCount == rowCount - lower + 1)
    }

    private func profileOpening(_ fixture: Fixture, rowCount: Int, pattern: Pattern) throws -> ProfileCapture {
        let capture = ProfileCapture()
        let context = Unmanaged.passUnretained(capture).toOpaque()
        let status = sqlite3_trace_v2(fixture.sql.handle, UInt32(SQLITE_TRACE_PROFILE), {
            _, context, statement, _ in
            guard let context, let statement else { return 0 }
            let capture = Unmanaged<ProfileCapture>.fromOpaque(context).takeUnretainedValue()
            capture.record(OpaquePointer(statement))
            return 0
        }, context)
        let interval: PassiveVisualHistoryInterval
        do {
            defer { _ = sqlite3_trace_v2(fixture.sql.handle, 0, nil, nil) }
            try #require(status == SQLITE_OK)
            interval = try open(fixture)
        }
        try assertExpected(interval, fixture: fixture, rowCount: rowCount, pattern: pattern)
        return capture
    }

    private func assertProfile(_ profile: ProfileCapture) throws {
        #expect(profile.counts[.unknown, default: 0] == 0)
        #expect(!profile.projectedForbiddenPayload)
        #expect(profile.counts[.owner] == 1)
        #expect(profile.counts[.anchors] == 1)
        #expect(profile.counts[.endpoint] == 1)
        #expect(profile.counts[.rangeCount] == 1)
        #expect(profile.counts[.stamp, default: 0] >= 2)
        #expect(profile.counts[.transaction, default: 0] >= 2)
        #expect(profile.total > 0)
    }

    private func report(rowCount: Int, pattern: Pattern, plainTimes: [Double], indexTimes: [Double],
                        plain: ProfileCapture, indexed: ProfileCapture) {
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let classes = StatementClass.allCases.map { kind in
            "\(kind.rawValue)=\(plain.steps[kind, default: 0])->\(indexed.steps[kind, default: 0])"
                + "(\(plain.counts[kind, default: 0])/\(indexed.counts[kind, default: 0]) statements)"
        }.joined(separator: " ")
        print("full-passive-interval rows=\(rowCount) pattern=\(pattern.rawValue) pairs=\(plainTimes.count)"
            + " warm_ms=\(median(plainTimes))->\(median(indexTimes))"
            + " total_vm=\(plain.total)->\(indexed.total) " + classes)
    }
}
