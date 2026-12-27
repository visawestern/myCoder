import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Exact passive task-event ownership")
struct PassivePointTaskEventPairTests {
    private let root = "/synthetic-point-event-pair"
    private let chat = "chat"
    private let t = Date(timeIntervalSince1970: 1_704_067_200)

    @Test("Imported wrong pairs cannot borrow or displace the selected request's bounded evidence")
    func foreignPairsDoNotRank() throws {
        let scratch = try TestDatabaseScratch.directory("passive-point-event-pair")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let f = try fixture(scratch)
        let requirement = try f.db.addPointNote(scope: f.scope, generation: f.generation,
            requestID: f.capture.requestID, kind: .requirement, detail: "Inspect synthetic control")
        let observed = try f.db.addPointNote(scope: f.scope, generation: f.generation,
            requestID: f.capture.requestID, kind: .observed, detail: "Local synthetic proof", reference: requirement.id)
        let original = try #require(try f.db.pointTaskDetails(scope: f.scope, generation: f.generation,
                                                               snapshot: f.capture))
        #expect(PointTaskReview.rows(original.events).map(\.evidence) == [observed])

        // Synthetic damaged import rows share the literal request ID but not
        // the immutable user/assistant pair. More than 256 would crowd out
        // the true history if pair filtering happened after the ranking cap.
        try f.sql.transaction(.immediate) {
            for index in 0..<260 {
                let event = PointTaskEvent(requestID: f.capture.requestID, sourceID: "local", kind: .failed,
                    detail: "Unrelated fixture", reference: requirement.id,
                    occurredAt: observed.occurredAt.addingTimeInterval(Double(index + 1)))
                try insert(f.sql, event: event,
                           user: index.isMultiple(of: 2) ? "other-user" : f.capture.userID,
                           assistant: index.isMultiple(of: 2) ? f.capture.assistantID : "other-assistant")
            }
            let wrongSource = PointTaskEvent(requestID: f.capture.requestID, sourceID: "unknown-author",
                kind: .failed, detail: "Wrong source in matching pair", reference: requirement.id,
                occurredAt: observed.occurredAt.addingTimeInterval(261))
            try insert(f.sql, event: wrongSource, user: f.capture.userID, assistant: f.capture.assistantID)
        }
        #expect(try f.sql.scalar("SELECT COUNT(*) FROM point_task_log") as? Int64 == Int64(original.events.count + 261))

        try f.sql.execute("PRAGMA query_only = ON")
        let writes = f.sql.totalChanges
        let actual = try #require(try f.db.pointTaskDetails(scope: f.scope, generation: f.generation,
                                                             snapshot: f.capture))
        #expect(actual.events == original.events)
        #expect(PointTaskReview.rows(actual.events).map(\.evidence) == [observed])
        #expect(f.sql.totalChanges == writes)
        #expect(try f.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("An unanswered, removed or retyped assistant is unknown without erasing valid local request events")
    func actualAssistantRequired() throws {
        let scratch = try TestDatabaseScratch.directory("passive-point-assistant-exists")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let f = try fixture(scratch)
        try seedJournal(f.sql, assistantID: f.capture.assistantID)
        let unanswered = try #require(try f.db.pointTaskDetails(scope: f.scope, generation: f.generation,
                                                                 snapshot: f.capture))
        #expect(try !f.db.hasUnambiguousPointTaskAssistant(f.sql, scope: f.scope, snapshot: f.capture))
        #expect(unanswered.events.map(\.kind) == [.request])
        #expect(unanswered.preparations == nil && unanswered.files == nil)

        let attempt = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: t))
        let preparation = try #require(RecordedLocalPreparationAttempts([attempt]))
        let reply = Message(id: f.capture.assistantID, role: .assistant, content: "Statement",
                            isFinished: true, recordedLocalPreparationAttempts: preparation)
        try #require(f.bridge.saveMessageReportingFailure(reply, sessionId: chat))
        let answered = try #require(try f.db.pointTaskDetails(scope: f.scope, generation: f.generation,
                                                               snapshot: f.capture))
        #expect(try f.db.hasUnambiguousPointTaskAssistant(f.sql, scope: f.scope, snapshot: f.capture))
        #expect(answered.preparations == preparation && answered.files?.rows.count == 1)

        // Retyping does not rewrite the earlier typed log facts. The current
        // assistant attribution itself must become unknown.
        let system = Message(id: f.capture.assistantID, role: .system, content: "Synthetic changed role", isFinished: true)
        try #require(f.bridge.saveMessageReportingFailure(system, sessionId: chat))
        let retyped = try #require(try f.db.pointTaskDetails(scope: f.scope, generation: f.generation,
                                                              snapshot: f.capture))
        #expect(try !f.db.hasUnambiguousPointTaskAssistant(f.sql, scope: f.scope, snapshot: f.capture))
        #expect(retyped.events == answered.events)
        #expect(retyped.preparations == nil && retyped.files == nil)

        try f.db.deleteMessage(id: f.capture.assistantID)
        try f.sql.execute("PRAGMA query_only = ON")
        let writes = f.sql.totalChanges
        let removed = try #require(try f.db.pointTaskDetails(scope: f.scope, generation: f.generation,
                                                              snapshot: f.capture))
        #expect(try !f.db.hasUnambiguousPointTaskAssistant(f.sql, scope: f.scope, snapshot: f.capture))
        #expect(removed.events == unanswered.events)
        #expect(removed.preparations == nil && removed.files == nil)
        #expect(f.sql.totalChanges == writes)
    }

    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let bridge: DatabaseBridge
        let scope: PassiveRecordedFileJournalScope
        let generation: DatabaseStartupReadReceipt
        let capture: PointRequestSnapshot
    }

    private func fixture(_ scratch: URL) throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: root, workspaceRoot: root))
        let prompt = "Check layout"
        let capture = PointRequestSnapshot(requestID: "request", userID: "user", assistantID: "assistant",
            mode: .pointContext, recordedAt: t, sessionID: chat, projectRoot: root,
            prompt: prompt, materials: [], sources: [], omitted: 0)
        var info = MessageSendInfo(sentAt: t)
        info.pointRequest = capture
        let user = Message(id: capture.userID, role: .user, content: prompt, isFinished: true, sendInfo: info)
        try #require(bridge.saveMessageReportingFailure(user, sessionId: chat))
        return .init(db: db, sql: sql, bridge: bridge, scope: scope, generation: generation, capture: capture)
    }

    private func insert(_ sql: Connection, event: PointTaskEvent, user: String, assistant: String) throws {
        let payload = Blob(bytes: Array(try JSONEncoder().encode(event)))
        try sql.run("""
            INSERT INTO point_task_log(event_id,session_id,project_root,request_id,user_id,assistant_id,kind,observed,payload)
            VALUES (?,?,?,?,?,?,?,?,?)
            """, event.id.uuidString, chat, root, event.requestID, user, assistant,
            event.kind.rawValue, event.occurredAt.timeIntervalSince1970, payload)
    }

    private func seedJournal(_ sql: Connection, assistantID: String) throws {
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        try sql.execute("""
            CREATE TABLE "\(table)" (session_id TEXT, action_type TEXT, target_path TEXT,
                                      created_at INTEGER, metadata TEXT, can_undo INTEGER)
            """)
        let prior = String(repeating: "1", count: 40)
        let later = String(repeating: "2", count: 40)
        let metadata = #"{"messageId":"\#(assistantID)","beforeBlob":"\#(prior)","afterBlob":"\#(later)"}"#
        try sql.run("""
            INSERT INTO "\(table)" VALUES (?, 'edit_file', ?, 1704067200, ?, 1)
            """, chat, root + "/Synthetic.swift", metadata)
    }
}
