import Foundation
import SQLite
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("G-A1 bounded exact pre-assistant human storage observation", .serialized)
struct TaskGuidanceLatestHumanStorageTests {
    @Test("Previous human evidence is bounded to the exact current chat and newest authored row",
          arguments: [false, true])
    func previousHumanEvidence(standalone: Bool) async throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic/guidance-prior"))
        let connection = try #require(db.db)
        let project = standalone ? ChatSession.standaloneProjectKey : "p"
        let directory = standalone ? "" : "/synthetic/guidance-prior"
        if !standalone { try db.insertProject(id: project, name: "P", path: directory) }
        try db.insertSession(id: "a", projectId: project, title: "A", directory: directory)
        try db.insertSession(id: "b", projectId: project, title: "B", directory: directory)
        let prior = "Создай standalone файл e\u{301}.html.\nНе трогай README."
        let current = "Почему ты начал с нуля вместо готового проекта?"
        try db.insertMessage(id: "prior-a", sessionId: "a", role: "user", content: prior)
        try db.insertMessage(id: "assistant-a", sessionId: "a", role: "assistant", content: "Unrelated assistant body")
        let currentA = Message(id: "current-a", role: .user, content: current,
            parts: MessagePartsBuilder.displayParts(text: current, images: []))
        let currentB = Message(id: "current-b", role: .user, content: "Foreign private text",
            parts: MessagePartsBuilder.displayParts(text: "Foreign private text", images: []))
        try #require(bridge.saveMessageReportingFailure(currentA, sessionId: "a"))
        try #require(bridge.saveMessageReportingFailure(currentB, sessionId: "b"))
        try connection.execute("UPDATE messages SET created_at=42")
        let generation = try #require(db.startupReadReceipt)
        let a = try db.readOrdinaryHistoryScope(sessionID: "a", expectedDirectory: directory, expectedGeneration: generation)
        let b = try db.readOrdinaryHistoryScope(sessionID: "b", expectedDirectory: directory, expectedGeneration: generation)
        try connection.execute("PRAGMA query_only=ON")
        let changes = connection.totalChanges
        let evidence = try await bridge.preparePreviousTaskGuidanceHuman(scope: a, currentUserID: "current-a", currentPrompt: current)
        #expect(evidence.map { Data($0.utf8) } == Data(prior.utf8))
        #expect(try db.readPreviousTaskGuidanceHuman(scope: nil, currentUserID: "current-a", currentPrompt: current) == nil)
        #expect(try db.readPreviousTaskGuidanceHuman(scope: a, currentUserID: nil, currentPrompt: current) == nil)
        #expect(try db.readPreviousTaskGuidanceHuman(scope: b, currentUserID: "current-b", currentPrompt: "Foreign private text") == nil)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readPreviousTaskGuidanceHuman(scope: b, currentUserID: "current-a", currentPrompt: current)
        }
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readPreviousTaskGuidanceHuman(scope: a, currentUserID: "current-a", currentPrompt: "Wrong text")
        }
        #expect(connection.totalChanges == changes)
        #expect(try connection.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Actual unfinished UI text, byte-exact latest row and bounded read; stale, foreign or unknown material denied",
          arguments: [false, true])
    func boundedLatestHuman(standalone: Bool) async throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic/task-guidance"))
        let sql = try #require(db.db)
        let project = standalone ? ChatSession.standaloneProjectKey : "fixture-project-e\u{301}"
        let directory = standalone ? "" : "/synthetic/task-guidance-e\u{301}"
        let session = "fixture-session-e\u{301}"
        let userID = "fixture-user-e\u{301}"
        let raw = "  Implement Swift API e\u{301}\n  "
        if !standalone { try db.insertProject(id: project, name: "Synthetic", path: directory) }
        try db.insertSession(id: session, projectId: project, title: "Private fixture", directory: directory)
        try db.insertSession(id: "foreign", projectId: project, title: "Unrelated fixture", directory: directory)
        try db.inTransaction {
            for index in 0..<70 {
                try db.insertMessage(id: "old-u-\(index)", sessionId: session, role: "user", content: "Old request")
                try db.insertMessage(id: "old-a-\(index)", sessionId: session, role: "assistant", content: "Old response")
            }
            try db.insertMessagePart(id: "old-tool", messageId: "old-a-69", type: "tool_call",
                toolName: "fixture", toolResult: String(repeating: "unrelated", count: 10_000), sequenceOrder: 0)
        }
        let sendInfo = MessageSendInfo(parameters: .init(maxTokens: 100), modelID: "fixture-model",
            providerID: "fixture-provider", tools: [], sentAt: Date(timeIntervalSince1970: 42))
        let human = Message(id: userID, role: .user, content: raw,
            parts: MessagePartsBuilder.displayParts(text: raw, images: []), sendInfo: sendInfo)
        try #require(!human.isFinished)
        try #require(bridge.saveMessageReportingFailure(human, sessionId: session))
        try db.insertMessage(id: "foreign-latest", sessionId: "foreign", role: "user", content: "Foreign synthetic text")
        try sql.execute("UPDATE messages SET created_at=42")
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory, expectedGeneration: generation)
        let exactPart = try #require(try sql.scalar("SELECT id FROM message_parts WHERE message_id=?", userID) as? String)
        let actualMetadata = try #require(try sql.scalar("SELECT metadata FROM messages WHERE id=?", userID) as? String)
        try sql.execute("PRAGMA query_only=ON")
        let changes = sql.totalChanges
        let trace = Mutex<[String]>([])
        sql.trace { statement in trace.withLock { $0.append(statement) } }
        defer { sql.trace(nil) }
        let first = try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
            userID: userID, rawAuthoredText: raw)
        sql.trace(nil)
        #expect(sql.totalChanges == changes)
        #expect(first.owner == scope.owner && first.storage == scope.storage)
        #expect(first.createdAtSeconds == 42 && !first.record.isFinished)
        #expect(Data(first.record.id.utf8) == Data(userID.utf8))
        #expect(Data(first.record.content.utf8) == Data(raw.utf8))
        #expect(first.record.metadata?.utf8.elementsEqual(actualMetadata.utf8) == true)
        #expect(MessageMetadataCodec.decode(first.record.metadata).sendInfo == sendInfo)
        let part = try #require(first.parts.first)
        #expect(first.parts.count == 1 && part.id.utf8.elementsEqual(exactPart.utf8))
        #expect(part.sequenceOrder == 0 && part.type == "text" && part.content?.utf8.elementsEqual(raw.utf8) == true)
        #expect(part.toolName == nil && part.toolArgs == nil && part.toolResult == nil && part.toolCallId == nil)
        let queries = trace.withLock { $0.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("SELECT ") } }
        #expect(queries.count == 3)
        let latestQuery = try #require(queries.first { $0.contains("ORDER BY created_at DESC, rowid DESC LIMIT 1") })
        let partQuery = try #require(queries.first { $0.contains("ORDER BY sequence_order, rowid LIMIT 2") })
        for query in [latestQuery, partQuery] {
            let plan = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + query))
            let detail = plan.compactMap { row in row.last as? String }.joined(separator: " ")
            #expect(detail.contains("SEARCH") && detail.contains("INDEX"))
            #expect(!detail.contains("TEMP B-TREE"))
        }
        let rechecked = try await bridge.prepareTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
            userID: userID, rawAuthoredText: raw)
        #expect(rechecked.rowID == first.rowID && rechecked.parts.first?.id == first.parts.first?.id)
        #expect(sql.totalChanges == changes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: "fixture-user-é", rawAuthoredText: raw)
        }
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: "  Implement Swift API é\n  ")
        }
        let foreign = OrdinaryStoredHistoryOwner(sessionID: "foreign", storedProjectID: project, storedDirectory: directory)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: foreign, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
        let aliased = OrdinaryStoredHistoryOwner(sessionID: "fixture-session-é", storedProjectID: project, storedDirectory: directory)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try db.readTaskGuidanceLatestHuman(owner: aliased, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
        try sql.execute("PRAGMA query_only=OFF")
        try sql.run("UPDATE messages SET is_streaming=1 WHERE id=?", userID)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
        try sql.run("UPDATE messages SET is_streaming=0 WHERE id=?", userID)
        let restored = try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
            userID: userID, rawAuthoredText: raw)
        #expect(restored.rowID == first.rowID && !restored.record.isFinished)
        try db.insertMessage(id: "newer-assistant", sessionId: session, role: "assistant", content: "New response")
        try sql.execute("UPDATE messages SET created_at=42 WHERE id='newer-assistant'")
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
        try sql.execute("DELETE FROM messages WHERE id='newer-assistant'")
        try db.insertMessagePart(id: "unexpected-tool", messageId: userID, type: "tool_call", toolResult: "Synthetic unknown",
            sequenceOrder: 1)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
        try sql.execute("DELETE FROM message_parts WHERE id='unexpected-tool'")
        try sql.run("UPDATE messages SET metadata=? WHERE id=?", #"{"wasInterrupted":true}"#, userID)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
        try sql.run("UPDATE messages SET metadata=? WHERE id=?", String(repeating: "x", count: 65_537), userID)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
        try sql.run("UPDATE messages SET metadata=? WHERE id=?", actualMetadata, userID)
        try sql.execute("CREATE TABLE synthetic_guidance_stamp_change(id INTEGER)")
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) {
            try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
                userID: userID, rawAuthoredText: raw)
        }
    }
}
