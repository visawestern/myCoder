import Foundation
import SQLite
import Synchronization
import Testing
@testable import MyCoderStorage

@Suite("Ordinary exact read of complete persisted chat history")
struct OrdinaryStoredHistoryReadTests {
    @Test("More than a full export chunk, original ordering, full results and no write or per-row query")
    func readsCompleteOwnedHistory() throws {
        let fixture = try Fixture()
        let db = fixture.database
        let sql = fixture.sql
        let fullResult = String(repeating: "result🙂\n", count: 50_000)
        let ids = (0..<452).map { "row-\(800 - $0)" }
        try db.inTransaction {
            for (index, id) in ids.enumerated() {
                try db.insertMessage(id: id, sessionId: fixture.owner.sessionID,
                    role: index.isMultiple(of: 2) ? "user" : "assistant",
                    content: "Message \(index)", reasoning: "Reason \(index)",
                    metadata: #"{"fixture":"data"}"#, isFinished: index != 451)
                if index % 3 == 1 {
                    try db.insertMessagePart(id: "\(id)-text", messageId: id, type: "text",
                                             content: "Visible \(index)", sequenceOrder: 0)
                }
            }
            try db.insertMessage(id: "inserted-later-with-earlier-time", sessionId: fixture.owner.sessionID,
                                 role: "system", content: "Earlier")
            try db.insertMessage(id: "foreign-message", sessionId: fixture.foreign.sessionID,
                                 role: "assistant", content: "Foreign")
            try db.insertMessagePart(id: "foreign-part", messageId: "foreign-message", type: "tool_call",
                                     toolName: "inspect", toolArgs: "{}", toolResult: "Foreign result",
                                     toolCallId: "same-provider-id", sequenceOrder: 0)
            try db.insertMessagePart(id: "native-done", messageId: ids[1], type: "tool_call",
                                     toolName: "inspect", toolArgs: #"{"path":"fixture"}"#, toolResult: fullResult,
                                     toolCallId: "same-provider-id", sequenceOrder: 2)
            try db.insertMessagePart(id: "legacy-empty", messageId: ids[1], type: "tool_call",
                                     toolName: "legacy", toolArgs: "", toolResult: "", sequenceOrder: 1)
            try db.insertMessagePart(id: "legacy-unknown", messageId: ids[1], type: "tool_call",
                                     toolName: "legacy", sequenceOrder: 1)
            try db.insertMessagePart(id: "last-pending", messageId: ids[451], type: "tool_call",
                                     toolName: "inspect", toolArgs: "{}", toolCallId: "pending", sequenceOrder: 5)
            try sql.execute("UPDATE messages SET created_at = 42")
            try sql.execute("UPDATE messages SET created_at = 41 WHERE id = 'inserted-later-with-earlier-time'")
            try sql.execute("UPDATE messages SET content = CAST(X'610062F09F9982' AS TEXT) WHERE id = 'row-800'")
        }
        try sql.execute("PRAGMA query_only = ON")
        let writes = sql.totalChanges
        let trace = Mutex<[String]>([])
        sql.trace { statement in trace.withLock { $0.append(statement) } }
        defer { sql.trace(nil) }

        let result = try fixture.read()
        #expect(result.owner == fixture.owner && result.storage == fixture.storage)
        #expect(result.entries.map(\.record.id) == ["inserted-later-with-earlier-time"] + ids)
        #expect(result.entries.allSatisfy { $0.record.sessionId.utf8.elementsEqual(fixture.owner.sessionID.utf8) })
        #expect(result.entries.first?.createdAtSeconds == 41)
        #expect(result.entries.dropFirst().allSatisfy { $0.createdAtSeconds == 42 })
        let rowIDs = result.entries.dropFirst().map(\.rowID)
        #expect(rowIDs == rowIDs.sorted())
        #expect(result.entries[1].record.content.utf8.elementsEqual([97, 0, 98, 240, 159, 153, 130]))
        #expect(result.entries[2].record.reasoning == "Reason 1")
        #expect(result.entries[2].record.metadata == #"{"fixture":"data"}"#)

        let old = result.entries[2].parts
        #expect(old.map(\.id) == ["\(ids[1])-text", "legacy-empty", "legacy-unknown", "native-done"])
        #expect(old.map(\.sequenceOrder) == [0, 1, 1, 2])
        #expect(old[1].toolCallId == nil && old[1].toolArgs == "" && old[1].toolResult == "")
        #expect(old[2].toolCallId == nil && old[2].toolArgs == nil && old[2].toolResult == nil)
        #expect(old[3].toolCallId == "same-provider-id" && old[3].toolArgs == #"{"path":"fixture"}"#)
        #expect(old[3].toolResult == fullResult && old[3].toolResult?.utf8.count == fullResult.utf8.count)
        #expect(result.entries.last?.record.isFinished == false)
        #expect(result.entries.last?.parts.last?.id == "last-pending")
        #expect(result.entries.last?.parts.last?.toolResult == nil)
        #expect(sql.totalChanges == writes)

        let selects = trace.withLock { statements in
            statements.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("SELECT ") }
        }
        #expect(selects.count == 3) // exact owner + two bulk SELECTs; no retries or N+1
    }

    @Test("Canonical-equivalent owner keys cannot admit another chat; raw IDs never merge")
    func exactOwnershipAndAliasedIDs() throws {
        let fixture = try Fixture()
        let first = "fixture-\u{00e9}"
        let second = "fixture-e\u{0301}"
        try #require(first == second && !first.utf8.elementsEqual(second.utf8))
        for (id, marker) in [(first, "composed"), (second, "decomposed")] {
            try fixture.database.insertMessage(id: id, sessionId: fixture.owner.sessionID,
                                               role: "assistant", content: marker)
            try fixture.database.insertMessagePart(id: "\(marker)-part", messageId: id, type: "tool_call",
                                                   toolName: "inspect", toolResult: marker, toolCallId: "one",
                                                   sequenceOrder: 0)
        }
        try fixture.database.insertMessage(id: "foreign-message", sessionId: fixture.foreign.sessionID,
                                           role: "assistant", content: "foreign")
        try fixture.database.insertMessagePart(id: "foreign-part", messageId: "foreign-message", type: "tool_call",
                                               toolName: "inspect", toolResult: "foreign", toolCallId: "one", sequenceOrder: 0)
        let stored = try fixture.read().entries
        #expect(stored.count == 2)
        #expect(stored[0].record.id.utf8.elementsEqual(first.utf8))
        #expect(stored[1].record.id.utf8.elementsEqual(second.utf8))
        #expect(stored.map { $0.parts.map(\.toolResult) } == [["composed"], ["decomposed"]])

        // Project and directory differ only under binary equality.
        let mixedProject = OrdinaryStoredHistoryOwner(sessionID: fixture.owner.sessionID,
            storedProjectID: fixture.foreign.storedProjectID, storedDirectory: fixture.owner.storedDirectory)
        let mixedDirectory = OrdinaryStoredHistoryOwner(sessionID: fixture.owner.sessionID,
            storedProjectID: fixture.owner.storedProjectID, storedDirectory: fixture.foreign.storedDirectory)
        let mixedSession = OrdinaryStoredHistoryOwner(sessionID: fixture.foreign.sessionID,
            storedProjectID: fixture.owner.storedProjectID, storedDirectory: fixture.owner.storedDirectory)
        for mixed in [mixedProject, mixedDirectory, mixedSession] {
            #expect(mixed != fixture.owner)
            #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) { try fixture.read(owner: mixed) }
        }
        #expect(try fixture.read(owner: fixture.foreign).entries.map(\.record.content) == ["foreign"])

        let bogus = OrdinaryStoredHistoryOwner(sessionID: fixture.owner.sessionID + "\0more",
            storedProjectID: fixture.owner.storedProjectID, storedDirectory: fixture.owner.storedDirectory)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidOwner) { try fixture.read(owner: bogus) }
    }

    @Test("Empty known owner differs from malformed rows, missing owner and database errors")
    func failedReadCannotLookEmptyOrPartial() throws {
        let fixture = try Fixture()
        #expect(try fixture.read().entries.isEmpty)
        let missing = OrdinaryStoredHistoryOwner(sessionID: "missing-chat",
            storedProjectID: fixture.owner.storedProjectID, storedDirectory: fixture.owner.storedDirectory)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) { try fixture.read(owner: missing) }

        for id in ["valid-first", "broken-second"] {
            try fixture.database.insertMessage(id: id, sessionId: fixture.owner.sessionID,
                                               role: "assistant", content: "Valid contents")
            try fixture.database.insertMessagePart(id: "\(id)-part", messageId: id, type: "tool_call",
                                                   toolName: "inspect", toolResult: "Result", sequenceOrder: 0)
        }
        try fixture.sql.execute("""
            UPDATE message_parts SET tool_result = CAST(X'FF' AS TEXT) WHERE id = 'broken-second-part'
            """)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { try fixture.read() }
        // Valid UTF-8 bytes stored in the wrong SQLite type are not text either.
        try fixture.sql.execute("UPDATE message_parts SET tool_result = X'6F6B' WHERE id = 'broken-second-part'")
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { try fixture.read() }
        try fixture.sql.execute("UPDATE message_parts SET tool_result = 'restored' WHERE id = 'broken-second-part'")
        try fixture.sql.execute("UPDATE messages SET is_finished = 2 WHERE id = 'broken-second'")
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { try fixture.read() }
        try fixture.sql.execute("UPDATE messages SET is_finished = 1 WHERE id = 'broken-second'")
        #expect(try fixture.read().entries.count == 2)

        try fixture.sql.execute("DROP TABLE message_parts")
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) { try fixture.read() }
        let stamp = try #require(fixture.database.localCommandStorageStamp(expectedGeneration: fixture.storage.generation))
        #expect(throws: SQLite.Result.self) {
            try fixture.database.readOrdinaryStoredHistory(owner: fixture.owner, expectedStorage: stamp)
        }
    }

    @Test("Replacing the prepared connection during the parts read cannot return a stale snapshot")
    func replacementDuringPartsIsRejected() throws {
        let original = try Fixture()
        let replacement = try Fixture()
        for (fixture, marker) in [(original, "old"), (replacement, "replacement")] {
            try fixture.database.insertMessage(id: "same-row", sessionId: fixture.owner.sessionID,
                                               role: "assistant", content: marker)
            try fixture.database.insertMessagePart(id: "same-part", messageId: "same-row",
                type: "tool_call", toolName: "inspect", toolResult: marker, sequenceOrder: 0)
        }
        let swapped = Mutex(false)
        let database = original.database
        let replacementConnection = replacement.sql
        original.sql.trace { statement in
            guard statement.contains("CROSS JOIN message_parts") else { return }
            let shouldSwap = swapped.withLock { done in
                guard !done else { return false }
                done = true
                return true
            }
            if shouldSwap { database.db = replacementConnection }
        }
        defer { original.sql.trace(nil) }
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) { try original.read() }
        #expect(swapped.withLock { $0 })
        #expect(try replacement.read().entries.first?.record.content == "replacement")
    }

    private struct Fixture {
        let database: DatabaseManager
        let sql: Connection
        let storage: LocalCommandStorageStamp
        let owner = OrdinaryStoredHistoryOwner(sessionID: "chat-\u{00e9}",
            storedProjectID: "project-\u{00e9}", storedDirectory: "/synthetic/\u{00e9}")
        let foreign = OrdinaryStoredHistoryOwner(sessionID: "chat-e\u{0301}",
            storedProjectID: "project-e\u{0301}", storedDirectory: "/synthetic/e\u{0301}")

        init() throws {
            let created = DatabaseManager.createInMemory()
            try #require(created.isInMemory && created.dbPath == ":memory:")
            self.database = created
            self.sql = try #require(created.db)
            let generation = try #require(created.startupReadReceipt)
            self.storage = try #require(created.localCommandStorageStamp(expectedGeneration: generation))
            for owner in [owner, foreign] {
                try database.insertProject(id: owner.storedProjectID, name: "Synthetic", path: owner.storedDirectory)
                try database.insertSession(id: owner.sessionID, projectId: owner.storedProjectID,
                                           title: "Synthetic", directory: owner.storedDirectory)
            }
        }

        func read(owner requested: OrdinaryStoredHistoryOwner? = nil) throws -> OrdinaryStoredHistorySnapshot {
            try database.readOrdinaryStoredHistory(owner: requested ?? owner, expectedStorage: storage)
        }
    }
}
