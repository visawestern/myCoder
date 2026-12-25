import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Optional passive user-anchor index startup")
struct PassiveUserAnchorIndexStartupTests {
    private static let indexName = "messages_passive_user_anchor_order"
    private static let sessionID = "fixture-chat"
    private static let token = "passiveanchorfixturetoken"

    private struct Position: Equatable {
        let id: Data
        let createdAt: Int64
        let rowID: Int64

        init(_ position: LocalDisplayHistoryPosition) {
            id = Data(position.id.utf8)
            createdAt = position.createdAt
            rowID = position.rowID
        }
    }

    private struct Snapshot: Equatable {
        let messages: [[Data]]
        let parts: [[Data]]
        let otherIndexes: [[Data]]
        let schemaVersion: Int64
        let search: [Data]
        let anchors: [Position]
    }

    private struct OrderKey: Equatable {
        let createdAt: Int64
        let rowID: Int64
    }

    private final class CapturedFailures: Sendable {
        let lines = Mutex<[String]>([])
    }

    private enum FixtureError: Error { case invalidSnapshot, optionalIndexWasNotDenied }

    @Test("Current prepared file without the optional index reopens without rewriting saved data")
    func actualReopenAndRoleTransition() throws {
        let scratch = try TestDatabaseScratch.directory("passive-anchor-index")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("fixture.sqlite"))
        defer { manager.disconnectForReset() }
        let initialReceipt = try #require(manager.startupReadReceipt)
        let original: Snapshot
        do {
            let sql = try #require(manager.db)
            try seed(manager, sql: sql)
            // Only remove the new index in this isolated file, reproducing a
            // prepared current schema whose messages precede the optimization.
            try sql.execute("DROP INDEX " + Self.indexName)
            original = try snapshot(manager, sql: sql)
            try #require(original.anchors.count == 11)
            #expect(original.anchors[0].id == Data(anchorID(11).utf8))
            #expect(original.anchors[1].id == Data(anchorID(10).utf8))
            #expect(original.anchors[0].rowID > original.anchors[1].rowID)
            #expect(original.messages.count == 105 && original.parts.count == 2)
            #expect(original.search == [Data("long-79".utf8)])
            #expect(try indexDefinition(sql) == nil)
        }

        manager.disconnectForReset()
        manager.reopenAfterReset()
        let firstReopen = try #require(manager.startupReadReceipt)
        #expect(firstReopen != initialReceipt)
        let installed: (sql: String, rootPage: Int64)
        do {
            let sql = try #require(manager.db)
            installed = try checkedIndex(sql)
            try assertTimeout(sql, seconds: 30, milliseconds: 30_000)
            let after = try snapshot(manager, sql: sql)
            #expect(after == original)
            let query = try actualAnchorQuery(sql)
            #expect(query.positions == original.anchors)
            #expect(query.plan.contains(Self.indexName))
            #expect(!query.plan.contains("TEMP B-TREE"))
        }

        manager.disconnectForReset()
        manager.reopenAfterReset()
        let secondReopen = try #require(manager.startupReadReceipt)
        #expect(secondReopen != firstReopen)
        let sql = try #require(manager.db)
        let second = try checkedIndex(sql)
        try assertTimeout(sql, seconds: 30, milliseconds: 30_000)
        #expect(second.sql == installed.sql)
        #expect(second.rootPage == installed.rootPage)
        let afterSecond = try snapshot(manager, sql: sql)
        #expect(afterSecond == original)
        try verifyActualRoleTransition(manager, sql: sql)
    }

    @Test("An optional index name collision cannot revoke otherwise prepared startup reads")
    func actualOptionalDDLFailureKeepsBaselineRead() throws {
        let scratch = try TestDatabaseScratch.directory("passive-anchor-index-collision")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("fixture.sqlite"))
        defer { manager.disconnectForReset() }
        let firstReceipt = try #require(manager.startupReadReceipt)
        let original: Snapshot
        do {
            let sql = try #require(manager.db)
            try seed(manager, sql: sql)
            try sql.execute("DROP INDEX " + Self.indexName)
            try sql.execute("CREATE TABLE " + Self.indexName + " (unrelated INTEGER)")
            try proveOptionalIndexDenied(sql)
            original = try snapshot(manager, sql: sql)
        }

        manager.disconnectForReset()
        let failures = CapturedFailures()
        AppLog.$failureSink.withValue({ line in failures.lines.withLock { $0.append(line) } }) {
            manager.reopenAfterReset()
        }
        let captured = failures.lines.withLock { $0 }
        try #require(captured.count == 1)
        #expect(captured[0].hasPrefix("⚠️ Create optional passive user anchor index failed:"))
        let reopened = try #require(manager.startupReadReceipt)
        #expect(reopened != firstReceipt)
        let sql = try #require(manager.db)
        try assertTimeout(sql, seconds: 30, milliseconds: 30_000)
        let type = try sql.scalar("SELECT type FROM sqlite_schema WHERE name = ?", Self.indexName) as? String
        #expect(type == "table")
        #expect(try indexDefinition(sql) == nil)
        let after = try snapshot(manager, sql: sql)
        #expect(after == original)
        let query = try actualAnchorQuery(sql)
        #expect(query.positions == original.anchors)
        #expect(!query.plan.contains(Self.indexName))
        try DatabaseStartupReadVerification.verify(sql, schemaVersion: DatabaseManager.schemaVersion)
    }

    @Test("A locked optional DDL has a short retry on its own connection and restores the timeout")
    func optionalBusyTimeoutRestoresExactPriorValue() throws {
        let scratch = try TestDatabaseScratch.directory("passive-anchor-index-busy")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let manager = DatabaseManager(preparingAt: url)
        defer { manager.disconnectForReset() }
        let receipt = try #require(manager.startupReadReceipt)
        let sql = try #require(manager.db)
        try seed(manager, sql: sql)
        try sql.execute("DROP INDEX " + Self.indexName)
        let original = try snapshot(manager, sql: sql)

        // This deliberately different timeout is confined to the isolated
        // test connection, proving the startup helper restores the prior
        // value rather than hard-coding the normal configured timeout.
        sql.busyTimeout = 5
        let failures = CapturedFailures()
        let locker = try Connection(url.path)
        try locker.transaction(.immediate) {
            let start = ContinuousClock.now
            AppLog.$failureSink.withValue({ line in failures.lines.withLock { $0.append(line) } }) {
                manager.createOptionalPassiveUserAnchorIndex(on: sql)
            }
            let elapsed = start.duration(to: .now)
            // Wide bound distinguishes the optional retry from the previous
            // five-second retry; this is not an index-build latency benchmark.
            #expect(elapsed < .seconds(2))
            try assertTimeout(sql, seconds: 5, milliseconds: 5_000)
        }
        let captured = failures.lines.withLock { $0 }
        try #require(captured.count == 1)
        #expect(captured[0].hasPrefix("⚠️ Create optional passive user anchor index failed:"))
        #expect(captured[0].contains("locked") || captured[0].contains("busy"))
        #expect(try indexDefinition(sql) == nil)
        #expect(manager.startupReadReceipt == receipt)
        let after = try snapshot(manager, sql: sql)
        #expect(after == original)
        try assertTimeout(sql, seconds: 5, milliseconds: 5_000)
    }

    private func assertTimeout(_ sql: Connection, seconds: Double, milliseconds: Int64) throws {
        #expect(sql.busyTimeout == seconds)
        let actual = try sql.scalar("PRAGMA busy_timeout") as? Int64
        #expect(actual == milliseconds)
    }

    private func anchorID(_ number: Int) -> String {
        switch number {
        case 10: return "anchor-é"
        case 11: return "anchor-e\u{301}"
        default: return "anchor-\(number)"
        }
    }

    private func seed(_ manager: DatabaseManager, sql: Connection) throws {
        try manager.insertProject(id: "fixture-project", name: "Fixture", path: "/fixture")
        try manager.insertSession(id: Self.sessionID, projectId: "fixture-project", title: "Saved", directory: "/fixture")
        try manager.insertSession(id: "foreign-chat", projectId: "fixture-project", title: "Foreign", directory: "/fixture")
        for number in 0..<12 {
            try manager.insertMessage(id: anchorID(number), sessionId: Self.sessionID,
                                      role: "user", content: "question \(number)")
            try manager.insertMessage(id: "answer-\(number)", sessionId: Self.sessionID,
                                      role: "assistant", content: "answer \(number)")
        }
        for number in 0..<80 {
            try manager.insertMessage(id: "long-\(number)", sessionId: Self.sessionID, role: "assistant",
                content: number == 79 ? Self.token : "saved reply \(number)",
                modelId: number == 79 ? "fixture-model" : nil, providerId: number == 79 ? "fixture-provider" : nil,
                reasoning: number == 79 ? "saved detail" : nil,
                metadata: number == 79 ? #"{"wasInterrupted":true}"# : nil, isFinished: number != 79)
        }
        try manager.insertMessage(id: "foreign-anchor", sessionId: "foreign-chat", role: "user", content: "foreign question")
        try manager.insertMessagePart(id: "fixture-text", messageId: "long-79", type: "text",
                                      content: "saved visible part", sequenceOrder: 0)
        try manager.insertMessagePart(id: "fixture-tool", messageId: "long-79", type: "tool_call",
                                      toolName: "fixture", toolArgs: "{}", toolResult: "saved fixture result", sequenceOrder: 1)
        // Every row shares the same second. SQLite rowid, not lexical or
        // normalized message ID, determines exact tie order.
        try sql.execute("UPDATE messages SET created_at = 42")
    }

    private func snapshot(_ manager: DatabaseManager, sql: Connection) throws -> Snapshot {
        let messages = try exactQuotedRows(sql, """
            SELECT quote(rowid), quote(id), quote(session_id), quote(role), quote(created_at),
                   quote(content), quote(reasoning), quote(is_streaming), quote(is_finished), quote(metadata),
                   quote(model_id), quote(provider_id), quote(prompt_tokens), quote(completion_tokens), quote(cost_usd),
                   quote(parent_message_id), quote(edit_of_message_id)
            FROM messages ORDER BY session_id COLLATE BINARY, created_at, rowid
            """)
        let parts = try exactQuotedRows(sql, """
            SELECT quote(rowid), quote(id), quote(message_id), quote(type), quote(content), quote(tool_name),
                   quote(tool_args), quote(tool_result), quote(tool_call_id), quote(sequence_order)
            FROM message_parts ORDER BY message_id COLLATE BINARY, sequence_order, rowid
            """)
        let otherIndexes = try exactQuotedRows(sql, """
            SELECT quote(name), quote(sql), quote(rootpage) FROM sqlite_schema
            WHERE type = 'index' AND name <> ? ORDER BY name COLLATE BINARY
            """, [Self.indexName])
        let version = try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64
        let found = try manager.searchMessages(query: Self.token)
        let latest = try PassiveVisualHistorySQL.positions(sql, sessionID: Self.sessionID,
            userOnly: true, newestFirst: true, limit: 11)
        let anchors = try #require(latest)
        return .init(messages: messages, parts: parts, otherIndexes: otherIndexes,
            schemaVersion: try #require(version), search: found.map { Data($0.utf8) },
            anchors: anchors.map(Position.init))
    }

    private func exactQuotedRows(_ sql: Connection, _ query: String, _ bindings: [Binding?] = []) throws -> [[Data]] {
        let rows = try SQLiteSafeQuery.rows(sql.prepare(query, bindings))
        return try rows.map { row in
            try row.map { field in
                guard let value = field as? String else { throw FixtureError.invalidSnapshot }
                return Data(value.utf8)
            }
        }
    }

    private func indexDefinition(_ sql: Connection) throws -> String? {
        try sql.scalar("SELECT sql FROM sqlite_schema WHERE type = 'index' AND name = ?", Self.indexName) as? String
    }

    private func checkedIndex(_ sql: Connection) throws -> (sql: String, rootPage: Int64) {
        let definition = try indexDefinition(sql)
        let actual = try #require(definition)
        #expect(actual.contains("ON messages(session_id, created_at) WHERE role = 'user' COLLATE BINARY"))
        let partial = try sql.scalar("SELECT partial FROM pragma_index_list('messages') WHERE name = ?", Self.indexName) as? Int64
        #expect(partial == 1)
        let rootPage = try sql.scalar("SELECT rootpage FROM sqlite_schema WHERE type = 'index' AND name = ?", Self.indexName) as? Int64
        return (actual, try #require(rootPage))
    }

    private func proveOptionalIndexDenied(_ sql: Connection) throws {
        do {
            try sql.execute("""
                CREATE INDEX IF NOT EXISTS messages_passive_user_anchor_order
                ON messages(session_id, created_at) WHERE role = 'user' COLLATE BINARY
                """)
        } catch {
            return
        }
        throw FixtureError.optionalIndexWasNotDenied
    }

    /// - Input: isolated actual prepared file and the existing source query.
    /// - Output: byte-exact returned positions and natural planner.
    /// - What: trace the actual helper rather than force a named index.
    /// - Dependencies: SQLite trace, existing positions and EXPLAIN.
    private func actualAnchorQuery(_ sql: Connection) throws -> (positions: [Position], plan: String) {
        var statements: [String] = []
        let positions: [LocalDisplayHistoryPosition]?
        do {
            sql.trace { statements.append($0) }
            defer { sql.trace(nil) }
            positions = try PassiveVisualHistorySQL.positions(sql, sessionID: Self.sessionID,
                userOnly: true, newestFirst: true, limit: 11)
        }
        try #require(statements.count == 1)
        let rows = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + statements[0]))
        let plan = rows.compactMap { row in row.count == 4 ? row[3] as? String : nil }.joined(separator: " | ")
        let actual = try #require(positions)
        return (actual.map(Position.init), plan)
    }

    private func orderKey(_ sql: Connection, id: String) throws -> OrderKey {
        let rows = try SQLiteSafeQuery.rows(sql.prepare("SELECT created_at, rowid FROM messages WHERE id = ? COLLATE BINARY", id))
        try #require(rows.count == 1)
        let created = rows[0][0] as? Int64, rowID = rows[0][1] as? Int64
        return .init(createdAt: try #require(created), rowID: try #require(rowID))
    }

    private func verifyActualRoleTransition(_ manager: DatabaseManager, sql: Connection) throws {
        let oldUser = anchorID(11)
        let oldAssistant = "long-79"
        let userKey = try orderKey(sql, id: oldUser)
        let assistantKey = try orderKey(sql, id: oldAssistant)
        try manager.insertMessage(id: oldUser, sessionId: Self.sessionID, role: "assistant", content: "edited fixture user")
        try manager.insertMessage(id: oldAssistant, sessionId: Self.sessionID, role: "user", content: "edited fixture reply")
        #expect(try orderKey(sql, id: oldUser) == userKey)
        #expect(try orderKey(sql, id: oldAssistant) == assistantKey)
        let after = try actualAnchorQuery(sql)
        #expect(after.positions.count == 11)
        #expect(after.positions.first?.id == Data(oldAssistant.utf8))
        #expect(after.positions.contains { $0.id == Data(anchorID(10).utf8) })
        #expect(!after.positions.contains { $0.id == Data(oldUser.utf8) })
        #expect(!after.positions.contains { $0.id == Data("foreign-anchor".utf8) })
        #expect(after.plan.contains(Self.indexName))
    }
}
