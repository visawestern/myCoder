import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Bounded previous point material receipt from saved request only")
struct PointPreviousMaterialReceiptTests {
    private typealias Material = PointRequestSnapshot.Material

    private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let owner: OrdinaryStoredHistoryOwner
        let scope: OrdinaryStoredHistoryScope
        let root: String
        let user = "current"
        let prompt = "Current raw question"

        init(standalone: Bool, database: DatabaseManager? = nil) throws {
            let db = database ?? DatabaseManager.createInMemory()
            if database == nil { try #require(db.isInMemory && db.dbPath == ":memory:") }
            let root = standalone ? ChatSession.standaloneProjectKey : "/synthetic/material-order"
            if !standalone { try db.insertProject(id: root, name: "Synthetic", path: root) }
            try db.insertSession(id: "own", projectId: root, title: "Synthetic", directory: root)
            try db.insertSession(id: "foreign", projectId: root, title: "Foreign", directory: root)
            let generation = try #require(db.startupReadReceipt)
            let scope = try db.readOrdinaryHistoryScope(sessionID: "own", expectedDirectory: root, expectedGeneration: generation)
            self.db = db
            self.root = root
            self.scope = scope
            owner = scope.owner
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic"))
        }

        func saveReceipt(id: String, session: String = "own", mode: ContextMode = .pointContext,
                         label: String) throws -> [Material] {
            let raw = "Prior " + id
            let position = PointRequestSnapshot.digest(label + "\0" + "1")
            let bytes = PointRequestSnapshot.digest("only synthesized body " + label)
            let materials = [Material(key: position, label: label, fingerprint: bytes, status: .added)]
            let at = Date(timeIntervalSince1970: 100)
            var info = MessageSendInfo(modelID: "fixture-model", providerID: "fixture-provider", tools: [], sentAt: at)
            info.pointRequest = PointRequestSnapshot(requestID: "request-" + id, userID: id,
                assistantID: "assistant-" + id, mode: mode, recordedAt: at, sessionID: session,
                projectRoot: root == ChatSession.standaloneProjectKey ? "" : root, prompt: raw,
                materials: materials, sources: [], omitted: 0)
            let message = Message(id: id, role: .user, content: raw, parts: [.text(raw)], sendInfo: info)
            try #require(bridge.saveMessageReportingFailure(message, sessionId: session))
            return materials
        }

        func appendCurrent() throws {
            let message = Message(id: user, role: .user, content: prompt, parts: [.text(prompt)])
            try #require(bridge.saveMessageReportingFailure(message, sessionId: owner.sessionID))
        }

        func read(mode: ContextMode = .pointContext, request: String = "new-request") throws -> [Material] {
            try db.readPreviousPointMaterialReceipt(owner: owner, expectedStorage: scope.storage,
                currentUserID: user, rawAuthoredText: prompt, currentRequestID: request, mode: mode)
        }
    }

    @Test("Actual older saved receipt is retrieved without a visible feed, with exact owner and no writes",
          arguments: [false, true])
    func previousSaved(standalone: Bool) async throws {
        let f = try Fixture(standalone: standalone)
        _ = try f.saveReceipt(id: "older", label: "older")
        let expected = try f.saveReceipt(id: "prior", label: "prior")
        _ = try f.saveReceipt(id: "foreign-prior", session: "foreign", label: "foreign")
        for index in 0..<35 {
            try f.db.insertMessage(id: "plain-\(index)", sessionId: f.owner.sessionID, role: "user", content: "Plain")
            try f.db.insertMessage(id: "reply-\(index)", sessionId: f.owner.sessionID, role: "assistant", content: "Reply")
        }
        try f.appendCurrent()
        let sql = try #require(f.db.db)
        try sql.execute("UPDATE messages SET created_at=42")
        try sql.execute("PRAGMA query_only=ON")
        let changes = sql.totalChanges
        let trace = Mutex<[String]>([])
        sql.trace { statement in trace.withLock { $0.append(statement) } }
        let actual = try f.read()
        sql.trace(nil)
        #expect(actual == expected)
        let statements = trace.withLock { $0 }
        let priorSQL = try #require(statements.first { $0.contains("WITH recent AS MATERIALIZED") })
        let eventSQL = try #require(statements.first { $0.contains("INDEXED BY point_task_once") })
        let priorPlan = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + priorSQL))
        let eventPlan = try SQLiteSafeQuery.rows(sql.prepare("EXPLAIN QUERY PLAN " + eventSQL))
        #expect(priorPlan.contains { ($0.last as? String)?.contains("messages_passive_user_anchor_order") == true })
        #expect(priorPlan.contains { ($0.last as? String)?.contains("point_task_request_user") == true })
        #expect(eventPlan.contains { ($0.last as? String)?.contains("point_task_once") == true })
        let remote = try await f.bridge.preparePreviousPointMaterialReceipt(owner: f.owner,
            expectedStorage: f.scope.storage, currentUserID: f.user, rawAuthoredText: f.prompt,
            currentRequestID: "new-request", mode: .pointContext)
        #expect(remote == expected)
        #expect(try f.read(mode: .orchestrator).isEmpty)
        #expect(try f.read(request: "request-prior").isEmpty)
        #expect(sql.totalChanges == changes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("No guide order is restored outside the bounded prior locator window")
    func windowBound() throws {
        let f = try Fixture(standalone: false)
        _ = try f.saveReceipt(id: "too-old", label: "outside")
        for index in 0..<96 {
            try f.db.insertMessage(id: "bounded-\(index)", sessionId: f.owner.sessionID, role: "user", content: "Plain")
        }
        try f.appendCurrent()
        #expect(try f.read().isEmpty)
    }

    @Test("Missing or foreign newest point metadata event cannot revive an older order",
          arguments: [false, true])
    func missingNewestEvent(foreign: Bool) throws {
        let f = try Fixture(standalone: false)
        _ = try f.saveReceipt(id: "older", label: "older")
        let expected = try f.saveReceipt(id: "prior", label: "prior")
        try f.appendCurrent()
        #expect(try f.read() == expected)
        let sql = try #require(f.db.db)
        if foreign {
            try sql.run("UPDATE point_task_log SET project_root='/foreign' WHERE request_id='request-prior'")
        } else {
            try sql.run("DELETE FROM point_task_log WHERE request_id='request-prior'")
        }
        #expect(try f.read().isEmpty)
    }

    @Test("A surviving newest request event with unusable metadata cannot revive an older order",
          arguments: [nil, "{}", "[]", "{\"sendInfo\":4}", "{\"metadataBeforeInterruption\":\"{}\"}"] as [String?])
    func survivingEvent(metadata: String?) throws {
        let f = try Fixture(standalone: false)
        _ = try f.saveReceipt(id: "older", label: "older")
        let expected = try f.saveReceipt(id: "prior", label: "prior")
        try f.appendCurrent()
        #expect(try f.read() == expected)
        let sql = try #require(f.db.db)
        try sql.run("UPDATE messages SET metadata=? WHERE id='prior'", metadata)
        #expect(try f.read().isEmpty)
        try sql.run("UPDATE point_task_log SET project_root='/foreign' WHERE request_id='request-prior'")
        #expect(try f.read().isEmpty)
    }

    @Test("A genuine recovery envelope is never unwrapped for prior order authority")
    func recoveryEnvelopeDenied() throws {
        let f = try Fixture(standalone: false)
        _ = try f.saveReceipt(id: "older", label: "older")
        let expected = try f.saveReceipt(id: "prior", label: "prior")
        try f.appendCurrent()
        let sql = try #require(f.db.db)
        let stored = try sql.scalar("SELECT metadata FROM messages WHERE id='prior'") as? String
        let original = try #require(stored)
        let wrapped = try MessageMetadataCodec.encodeInterruptedRecovery(original)
        try sql.run("UPDATE messages SET metadata=? WHERE id='prior'", wrapped)
        #expect(try f.read().isEmpty)
        try sql.run("UPDATE messages SET metadata=? WHERE id='prior'", original)
        #expect(try f.read() == expected)
    }

    @Test("Missing or mismatched lookup indexes deny order without broad history scans",
          arguments: ["messages_passive_user_anchor_order", "point_task_request_user", "point_task_once"])
    func absentIndexDenied(name: String) throws {
        let f = try Fixture(standalone: false)
        _ = try f.saveReceipt(id: "prior", label: "prior")
        try f.appendCurrent()
        let sql = try #require(f.db.db)
        try sql.execute("DROP INDEX " + name)
        // An unrelated index with the expected name is not proof of an indexed lookup.
        try sql.execute("CREATE INDEX " + name + " ON messages(role)")
        let generation = try #require(f.db.startupReadReceipt)
        let renewed = try f.db.readOrdinaryHistoryScope(sessionID: f.owner.sessionID,
            expectedDirectory: f.owner.storedDirectory, expectedGeneration: generation)
        #expect(throws: (any Error).self) {
            _ = try f.db.readPreviousPointMaterialReceipt(owner: renewed.owner, expectedStorage: renewed.storage,
                currentUserID: f.user, rawAuthoredText: f.prompt, currentRequestID: "new-request", mode: .pointContext)
        }
    }

    @Test("Existing private database restores only the additive lookup index on each reopen")
    func indexReopen() throws {
        let scratch = try TestDatabaseScratch.directory("point-prior-index")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let database = DatabaseManager(preparingAt: scratch.appendingPathComponent("only-synthetic.sqlite"))
        defer { database.disconnectForReset() }
        let f = try Fixture(standalone: false, database: database)
        let expected = try f.saveReceipt(id: "prior", label: "prior")
        try f.appendCurrent()
        let before = try indexWitness(database)
        let firstGeneration = try #require(database.startupReadReceipt)
        do {
            let sql = try #require(database.db)
            try sql.execute("DROP INDEX point_task_request_user")
        }
        database.disconnectForReset()
        database.reopenAfterReset()
        let generation = try #require(database.startupReadReceipt)
        #expect(generation != firstGeneration)
        #expect(try indexWitness(database) == before)
        let scope = try database.readOrdinaryHistoryScope(sessionID: f.owner.sessionID,
            expectedDirectory: f.owner.storedDirectory, expectedGeneration: generation)
        #expect(try database.readPreviousPointMaterialReceipt(owner: scope.owner, expectedStorage: scope.storage,
            currentUserID: f.user, rawAuthoredText: f.prompt, currentRequestID: "new-request", mode: .pointContext) == expected)
        database.disconnectForReset()
        database.reopenAfterReset()
        #expect(try indexWitness(database) == before)
    }

    private func indexWitness(_ database: DatabaseManager) throws -> [Data] {
        let sql = try #require(database.db)
        #expect(try sql.scalar("SELECT MAX(version) FROM schema_version") as? Int64 == Int64(DatabaseManager.schemaVersion))
        #expect(try sql.scalar("SELECT COUNT(*) FROM sqlite_schema WHERE type='index' AND name='point_task_request_user'") as? Int64 == 1)
        let values = try SQLiteSafeQuery.rows(sql.prepare("""
            SELECT CAST(content AS BLOB),CAST(metadata AS BLOB) FROM main.messages WHERE id='prior'
            UNION ALL
            SELECT payload,CAST(event_id AS BLOB) FROM main.point_task_log WHERE request_id='request-prior'
            """))
        #expect(values.count == 2)
        return try values.flatMap { row in
            try row.map { value in
                let bytes = try #require(value as? Blob)
                return Data(bytes.bytes)
            }
        }
    }

    @Test("Damaged newest prior receipt never falls back and a changed current authored row fails closed")
    func staleOrMalformed() throws {
        let f = try Fixture(standalone: false)
        _ = try f.saveReceipt(id: "older", label: "older")
        let expected = try f.saveReceipt(id: "prior", label: "prior")
        try f.appendCurrent()
        #expect(try f.read() == expected)
        let sql = try #require(f.db.db)
        let rawMetadata = try sql.scalar("SELECT metadata FROM messages WHERE id='prior'") as? String
        let original = try #require(rawMetadata)
        try sql.run("UPDATE messages SET content='edited prior' WHERE id='prior'")
        #expect(try f.read().isEmpty)
        try sql.run("UPDATE messages SET content='Prior prior' WHERE id='prior'")
        try sql.run("UPDATE messages SET metadata='damaged' WHERE id='prior'")
        #expect(try f.read().isEmpty)
        try sql.run("UPDATE messages SET metadata=? WHERE id='prior'", original)
        #expect(try f.read() == expected)
        try sql.run("UPDATE point_task_log SET payload=? WHERE request_id='request-prior'", Blob(bytes: [0]))
        #expect(try f.read().isEmpty)
        try sql.run("UPDATE messages SET content='edited current' WHERE id='current'")
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { _ = try f.read() }
        try sql.run("UPDATE messages SET content=? WHERE id='current'", f.prompt)
        try f.db.insertMessage(id: "later", sessionId: f.owner.sessionID, role: "assistant", content: "Later")
        #expect(throws: OrdinaryStoredHistoryReadError.invalidRecord) { _ = try f.read() }
        try sql.execute("CREATE TABLE synthetic_point_stamp_change(id INTEGER)")
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) { _ = try f.read() }
    }
}
