import Foundation
import SQLite
import Testing
@testable import MyCoderStorage

/// Diagnostic only. There is no former user-turn projection to compare:
/// the old row-count tail produced a different payload, so its elapsed time
/// is not a matched denominator for this metadata-only query.
@Suite("Local user-turn boundary query timing", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_LOCAL_TURN_BOUNDARY_MEASURE"] == "1"))
struct LocalDisplayTurnBoundaryTimingTests {
    private struct Row {
        let position: LocalDisplayHistoryPosition
        let role: String
    }

    @Test("Report exact query time on 11 and 4000 stored rows, including a long last turn")
    func reportMetadataReadTimes() throws {
        for count in [11, 4_000] {
            let db = try fixture(rowCount: count)
            let all = try oracleRows(db)
            try #require(all.count == count)
            let latest = expected(all: all, before: nil)
            let first = try #require(latest.userAnchors.first)
            let older = expected(all: all, before: first)
            if count == 4_000 {
                // 81 assistant rows after the final user: a 60-row tail
                // cannot contain even its own question.
                try #require(all.last?.position.id == "long-reply-80")
                try #require(all.suffix(81).allSatisfy { $0.role == "assistant" })
                #expect(latest.userAnchors.count == 10 && latest.precedingUser != nil)
                #expect(older.userAnchors.count == 10 && older.precedingUser != nil)
            } else {
                #expect(latest.userAnchors.count == 5 && latest.precedingUser == nil)
                #expect(older.userAnchors.isEmpty && older.upper == first)
            }

            // Prepare and validate both paths before recording timings.
            let warmLatest = try db.readLocalDisplayTurnBoundaries(sessionID: "fixture", count: 10)
            let warmOlder = try db.readLocalDisplayTurnBoundaries(
                sessionID: "fixture", beforeUserID: first.id, count: 10
            )
            try #require(warmLatest == latest)
            try #require(warmOlder == older)
            for sample in 1...5 {
                for isOlder in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let before = isOlder ? first.id : nil
                    let wanted = isOlder ? older : latest
                    let began = DispatchTime.now().uptimeNanoseconds
                    let actual = try db.readLocalDisplayTurnBoundaries(
                        sessionID: "fixture", beforeUserID: before, count: 10
                    )
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - began) / 1_000_000
                    try #require(actual == wanted)
                    print("P01_TURN_BOUNDARY rows=\(count) sample=\(sample)"
                          + " mode=\(isOlder ? "older" : "latest") anchors=\(wanted.userAnchors.count) ms=\(elapsed)")
                }
            }
        }
    }

    /// Independent reference from the complete, tiny-purpose fixture's
    /// ordered metadata; never called inside the measured interval.
    private func expected(
        all: [Row], before: LocalDisplayHistoryPosition?
    ) -> LocalDisplayTurnBoundaries {
        let eligible = all.prefix { before == nil || $0.position != before }
        let anchors = eligible.filter { $0.role == "user" }.map(\.position)
        let selected = Array(anchors.suffix(10))
        let preceding = anchors.count > 10 ? anchors[anchors.count - 11] : nil
        return LocalDisplayTurnBoundaries(
            userAnchors: selected, precedingUser: preceding,
            upper: before ?? all.last?.position, upperIsExclusive: before != nil
        )
    }

    private func oracleRows(_ database: DatabaseManager) throws -> [Row] {
        let db = try #require(database.db)
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT id, created_at, rowid, role FROM messages
            WHERE session_id = 'fixture'
            ORDER BY created_at ASC, rowid ASC
            """))
        return try rows.map { row in
            let id = try #require(row[0] as? String)
            let timestamp = try #require(row[1] as? Int64)
            let rowID = try #require(row[2] as? Int64)
            let role = try #require(row[3] as? String)
            return Row(position: LocalDisplayHistoryPosition(id: id, createdAt: timestamp, rowID: rowID),
                       role: role)
        }
    }

    private func fixture(rowCount: Int) throws -> DatabaseManager {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        try #require(db.isInMemory && db.dbPath == ":memory:")
        try db.insertProject(id: "timing", name: "Synthetic", path: "/synthetic-turn-timing")
        for session in ["fixture", "foreign"] {
            try db.insertSession(id: session, projectId: "timing", title: session,
                                 directory: "/synthetic-turn-timing")
        }
        let pairs = rowCount == 11 ? 4 : 1_959
        let trailing = rowCount - pairs * 2 - 1
        try db.inTransaction {
            for index in 0..<pairs {
                try db.insertMessage(id: "question-\(index)", sessionId: "fixture",
                                     role: "user", content: "Synthetic question")
                try db.insertMessage(id: "reply-\(index)", sessionId: "fixture",
                                     role: "assistant", content: "Synthetic reply")
                if index.isMultiple(of: 250) {
                    try db.insertMessage(id: "foreign-\(index)", sessionId: "foreign",
                                         role: "user", content: "Synthetic other chat")
                }
            }
            try db.insertMessage(id: "last-question", sessionId: "fixture",
                                 role: "user", content: "Synthetic question")
            for index in 0..<trailing {
                try db.insertMessage(id: "long-reply-\(index)", sessionId: "fixture",
                                     role: "assistant", content: "Synthetic reply")
            }
            try sql.execute("UPDATE messages SET created_at = 42")
        }
        return db
    }
}
