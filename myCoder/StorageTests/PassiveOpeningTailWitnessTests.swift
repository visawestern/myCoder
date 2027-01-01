import Foundation
import MyCoderStorageTestSupport
import SQLite
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage

/// Private, in-memory SQLite only. The ordinary and witness-bearing readers
/// use the same persisted rows and lazy part conversion. No application,
/// profile, provider, tool execution or active history workflow is invoked.
@Suite("Passive opening tail witness")
struct PassiveOpeningTailWitnessTests {
    @Test("Same bounded SQLite tail and lite parts in exactly two SELECTs")
    func exactTailAndQueryParity() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("opening-tail-\(UUID())")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        let session = "fixture-owner"
        let foreign = "fixture-foreign"
        try db.insertProject(id: "opening", name: "Fixture", path: root.path)
        try db.insertSession(id: session, projectId: "opening", title: "Fixture", directory: root.path)
        try db.insertSession(id: foreign, projectId: "opening", title: "Other", directory: root.path)
        // IDs decrease while insertion order increases; all timestamps collide.
        // A lexicographic ID tie-breaker or foreign session gap would fail.
        let ids = (0..<64).map { "row-\(100 - $0)" }
        try db.inTransaction {
            for (index, id) in ids.enumerated() {
                try db.insertMessage(id: id, sessionId: session,
                    role: index.isMultiple(of: 2) ? "user" : "assistant",
                    content: "Body🙂\(index)", reasoning: "Reason\(index)",
                    metadata: MessageMetadataCodec.encode(sendInfo: nil, contextSummary: "Summary\(index)",
                                                          wasInterrupted: index.isMultiple(of: 7)),
                    isFinished: !index.isMultiple(of: 5))
                try db.insertMessagePart(id: "\(id)-text", messageId: id, type: "text",
                                         content: "Visible \(index)", sequenceOrder: 0)
                try db.insertMessagePart(id: "\(id)-reason", messageId: id, type: "reasoning",
                                         content: "Hidden \(index)", sequenceOrder: 1)
                try db.insertMessagePart(id: "\(id)-result", messageId: id, type: "tool_call",
                                         toolName: "fixture", toolArgs: "{}", toolResult: "Result🙂",
                                         toolCallId: "call-\(id)", sequenceOrder: 2)
                // An interleaved, foreign item must never appear in the witness.
                if index.isMultiple(of: 4) {
                    try db.insertMessage(id: "foreign-\(index)", sessionId: foreign, role: "user", content: "Other")
                }
            }
        }
        let connection = try #require(db.db)
        try connection.execute("UPDATE messages SET created_at = 42")
        let expected = Array(ids.suffix(60))
        let trace = Mutex<[String]>([])
        connection.trace { sql in trace.withLock { $0.append(sql) } }
        let ordinary = bridge.loadMessageTail(sessionId: session, take: 60)
        let before = trace.withLock { statements in
            let value = statements
            statements.removeAll()
            return value
        }
        let opening = bridge.loadPassiveOpeningTail(sessionId: session, take: 60)
        connection.trace(nil)
        let after = trace.withLock { $0 }
        #expect(before.count == 2 && after.count == 2)
        #expect(before.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("SELECT ") })
        #expect(after.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("SELECT ") })
        // The parts reader intentionally deduplicates with a Set: SQL IN
        // argument order is irrelevant and may differ between these reads.
        // Validate the same projection/filter/order and every bound fixture ID.
        let previousSQL = try #require(before.last)
        let currentSQL = try #require(after.last)
        let previousBatch = try #require(partsBatch(previousSQL))
        let currentBatch = try #require(partsBatch(currentSQL))
        #expect(previousBatch.prefix == currentBatch.prefix)
        #expect(previousBatch.suffix == currentBatch.suffix)
        #expect(previousBatch.suffix.contains("ORDER BY message_id, sequence_order ASC"))
        let exactExpectedBytes = expected.sorted().map { Array($0.utf8) }
        #expect(previousBatch.ids.sorted().map { Array($0.utf8) } == exactExpectedBytes)
        #expect(currentBatch.ids.sorted().map { Array($0.utf8) } == exactExpectedBytes)
        let witness = try #require(opening.witness)
        #expect(witness.sessionID == session && witness.limit == 60)
        #expect(witness.databaseGeneration == db.startupReadReceipt)
        #expect(witness.positions.map(\.id) == expected)
        #expect(witness.positions.allSatisfy { $0.createdAt == 42 })
        #expect(zip(witness.positions, witness.positions.dropFirst()).allSatisfy { $0.0.rowID < $0.1.rowID })
        #expect(ordinary.map(\.id) == expected && opening.messages.map(\.id) == expected)
        // Obtain actual keys through the independent exact span reader after
        // query-count capture; this is a test oracle, not another opening query.
        let oracleRead = try db.readLocalDisplayHistorySpan(sessionID: session, userAnchorCount: 30)
        let oracle = try #require(oracleRead)
        #expect(oracle.rows.map(\.position) == witness.positions)
        for (ordinaryRow, witnessedRow) in zip(ordinary, opening.messages) {
            try verify(ordinaryRow, witnessedRow)
        }
        #expect(try db.countMessages(sessionId: session) == 64)
        #expect(try db.countMessages(sessionId: foreign) == 16)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    /// This fixture uses ASCII hyphenated IDs, so each expanded SQLite
    /// literal must be a simple quoted ID, not an unbound placeholder.
    private func partsBatch(_ sql: String) -> (prefix: String, ids: [String], suffix: String)? {
        guard let opening = sql.range(of: "WHERE message_id IN ("),
              let closing = sql[opening.upperBound...].firstIndex(of: ")") else { return nil }
        let tokens = sql[opening.upperBound..<closing].split(separator: ",", omittingEmptySubsequences: false)
        var ids: [String] = []
        for token in tokens {
            let literal = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard literal.count > 2, literal.first == "'", literal.last == "'" else { return nil }
            let id = String(literal.dropFirst().dropLast())
            guard !id.contains("'") else { return nil }
            ids.append(id)
        }
        return (String(sql[..<opening.upperBound]), ids, String(sql[closing...]))
    }

    private func verify(_ lhs: Message, _ rhs: Message) throws {
        #expect(lhs.id == rhs.id && lhs.role == rhs.role)
        #expect(lhs.content == rhs.content && lhs.reasoning == rhs.reasoning)
        #expect(lhs.isFinished == rhs.isFinished && lhs.wasInterrupted == rhs.wasInterrupted)
        #expect(lhs.contextSummary == rhs.contextSummary && lhs.sendInfo == rhs.sendInfo)
        #expect(lhs.isStreaming == rhs.isStreaming)
        #expect(lhs.litePartRecordIDs == rhs.litePartRecordIDs)
        #expect(lhs.toolResultMeta == rhs.toolResultMeta)
        #expect(lhs.liteToolResultSnapshotID != nil && rhs.liteToolResultSnapshotID != nil)
        try #require(lhs.parts.count == 3 && rhs.parts.count == 3)
        guard case let .text(a) = lhs.parts[0], case let .text(b) = rhs.parts[0],
              case let .reasoning(c) = lhs.parts[1], case let .reasoning(d) = rhs.parts[1],
              case let .toolCall(n1, a1, r1, id1) = lhs.parts[2],
              case let .toolCall(n2, a2, r2, id2) = rhs.parts[2] else {
            Issue.record("Unexpected lite part shape")
            return
        }
        #expect(a == b && c == d && c.isEmpty)
        #expect(n1 == n2 && a1 == a2 && r1 == nil && r2 == nil && id1 == id2)
    }

    @Test("A connection replacement during either SELECT withholds opening authority", arguments: [false, true])
    func connectionChangeDeniesWitness(swapDuringParts: Bool) throws {
        let database = DatabaseManager.createInMemory()
        let replacement = DatabaseManager.createInMemory()
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("opening-reset-\(UUID())")
        for (db, text) in [(database, "Before"), (replacement, "After")] {
            try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
            try db.insertSession(id: "owned", projectId: "fixture", title: "Fixture", directory: root.path)
            try db.insertMessage(id: "same", sessionId: "owned", role: "user", content: text)
            try db.insertMessagePart(id: "same-text", messageId: "same", type: "text",
                                     content: text, sequenceOrder: 0)
        }
        let initial = try #require(database.startupReadReceipt)
        let firstConnection = try #require(database.db)
        let secondConnection = try #require(replacement.db)
        let didReplace = Mutex(false)
        // Test-owned connection only. Existing SELECT already holds the old
        // connection. Swap it either during the message-table statement or
        // during the separate lite-parts read; both fences are required.
        firstConnection.trace { sql in
            let statement = sql.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard statement.hasPrefix("SELECT "),
                  statement.contains("FROM MESSAGE_PARTS") == swapDuringParts else { return }
            let swap = didReplace.withLock { state in
                guard !state else { return false }
                state = true
                return true
            }
            if swap { database.db = secondConnection }
        }
        defer { firstConnection.trace(nil) }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
        let read = bridge.loadPassiveOpeningTail(sessionId: "owned", take: 60)
        #expect(didReplace.withLock { $0 })
        #expect(database.startupReadReceipt != initial)
        #expect(read.messages.map(\.id) == ["same"])
        #expect(read.witness == nil)
        // Even a stable manually assigned connection provides ordinary rows
        // but not a prepared generation receipt.
        let retry = bridge.loadPassiveOpeningTail(sessionId: "owned", take: 60)
        #expect(retry.messages.map(\.content) == ["After"] && retry.witness == nil)
    }

    @Test("Unknown persisted role preserves ordinary fallback but cannot become an opening anchor")
    func unknownRoleCannotAuthorizeOpening() throws {
        let db = DatabaseManager.createInMemory()
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("opening-role-\(UUID())")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: "owned", projectId: "fixture", title: "Fixture", directory: root.path)
        try db.insertMessage(id: "unknown", sessionId: "owned", role: "fixture-unknown", content: "Text")
        let ordinary = bridge.loadMessageTail(sessionId: "owned", take: 60)
        let candidate = bridge.loadPassiveOpeningTail(sessionId: "owned", take: 60)
        #expect(ordinary.map(\.id) == ["unknown"] && ordinary.first?.role == .user)
        #expect(candidate.messages.first?.role == ordinary.first?.role)
        #expect(candidate.witness == nil)
    }

    @Test("Empty and invalid limits do not fabricate witness; full tail remains unchanged")
    func emptyAndBounds() throws {
        let db = DatabaseManager.createInMemory()
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("opening-empty-\(UUID())")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: root)
        try db.insertProject(id: "fixture", name: "Fixture", path: root.path)
        try db.insertSession(id: "empty", projectId: "fixture", title: "Fixture", directory: root.path)
        let empty = bridge.loadPassiveOpeningTail(sessionId: "empty", take: 60)
        #expect(empty.messages.isEmpty && empty.witness == nil)
        try db.insertMessage(id: "one", sessionId: "empty", role: "user", content: "One")
        let invalid = bridge.loadPassiveOpeningTail(sessionId: "empty", take: 0)
        #expect(invalid.messages.isEmpty && invalid.witness == nil)
        let beyond = bridge.loadPassiveOpeningTail(sessionId: "empty", take: 251)
        #expect(beyond.messages.map(\.id) == ["one"] && beyond.witness == nil)
        let valid = bridge.loadPassiveOpeningTail(sessionId: "empty", take: 60)
        #expect(valid.messages.map(\.id) == ["one"])
        #expect(valid.witness?.positions.map(\.id) == ["one"])
    }
}
