import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Passive current point-request owner")
struct PassivePointTaskSavedOwnerTests {
    private let project = "/synthetic-point-owner"
    private let chat = "synthetic-chat"
    private let time = Date(timeIntervalSince1970: 1_704_067_200.25)
    private let sharedPrefix = String(repeating: "x", count: 360)
    private var prompt: String { sharedPrefix + " Check caf\u{e9} layout" }

    @Test("A same-ID prompt edit or replaced capture cannot show the old evidence")
    func staleSnapshotAfterSameIDEdit() throws {
        let scratch = try TestDatabaseScratch.directory("point-saved-owner")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: project, name: "Synthetic", path: project)
        try db.insertSession(id: chat, projectId: project, title: "Synthetic", directory: project)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: project,
                                                                 workspaceRoot: project))
        let captured = snapshot(id: "target", prompt: prompt, date: time)
        let neighbor = snapshot(id: "neighbor", prompt: "Separate request", date: time.addingTimeInterval(1))
        try saveFixture(bridge, captured, prompt: prompt)
        try saveFixture(bridge, neighbor, prompt: "Separate request")
        let requirement = try db.addPointNote(scope: scope, generation: generation, requestID: captured.requestID,
                                               kind: .requirement, detail: "Check synthetic control")
        let observation = try db.addPointNote(scope: scope, generation: generation, requestID: captured.requestID,
                                               kind: .observed, detail: "Control exists", reference: requirement.id)
        let original = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: captured))
        let separate = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: neighbor))
        let history = try #require(try db.pointEvents(scope: scope, generation: generation))
        #expect(PointTaskReview.rows(original.events).map(\.evidence) == [observation])
        #expect(original.preparations == nil && separate.preparations == nil)

        // Swift String equality regards these forms as equivalent. The prompt
        // digest must nevertheless distinguish the actually persisted UTF-8.
        let edited = sharedPrefix + " Check cafe\u{301} layout"
        #expect(edited == prompt && !edited.utf8.elementsEqual(prompt.utf8))
        #expect(PointTaskEvent.excerpt(edited) == PointTaskEvent.excerpt(prompt))
        try saveFixture(bridge, captured, prompt: edited)
        let raw = try #require(try sql.scalar("SELECT content FROM messages WHERE id=?", captured.userID) as? String)
        #expect(raw.utf8.elementsEqual(edited.utf8))
        try checkUnavailable(db, sql: sql, scope: scope, generation: generation, stale: [captured],
                             neighbor: neighbor, neighborEvents: separate.events, log: history)

        // A later capture with the same literal IDs and a valid digest for the
        // new body still has no new request event. Do not lend it old checks.
        let replacement = snapshot(id: "target", prompt: edited, date: time.addingTimeInterval(2))
        try saveFixture(bridge, replacement, prompt: edited)
        try checkUnavailable(db, sql: sql, scope: scope, generation: generation, stale: [captured, replacement],
                             neighbor: neighbor, neighborEvents: separate.events, log: history)

        try saveFixture(bridge, captured, prompt: prompt, includeCapture: false)
        try checkUnavailable(db, sql: sql, scope: scope, generation: generation, stale: [captured],
                             neighbor: neighbor, neighborEvents: separate.events, log: history)
        try saveFixture(bridge, captured, prompt: prompt, role: .system)
        try checkUnavailable(db, sql: sql, scope: scope, generation: generation, stale: [captured],
                             neighbor: neighbor, neighborEvents: separate.events, log: history)

        // Exact original metadata and bytes are available again; the guard is
        // a read refusal, not deletion, reconstruction, or permanent quarantine.
        try saveFixture(bridge, captured, prompt: prompt)
        try sql.execute("PRAGMA query_only = ON")
        let restored = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: captured))
        #expect(restored.events == original.events)
        #expect(try db.pointEvents(scope: scope, generation: generation) == history)
    }

    @Test("NUL text and IDs cannot masquerade as the saved prefix")
    func strictUTF8AndNULAliases() throws {
        let scratch = try TestDatabaseScratch.directory("point-saved-owner-nul")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: project, name: "Synthetic", path: project)
        try db.insertSession(id: chat, projectId: project, title: "Synthetic", directory: project)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: project,
                                                                 workspaceRoot: project))
        let captured = snapshot(id: "target", prompt: prompt, date: time, materialLabel: "Caf\u{e9}")
        try saveFixture(bridge, captured, prompt: prompt)
        let original = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: captured))
        let event = try #require(original.events.first)
        let normalized = snapshot(id: "target", prompt: prompt, date: time, materialLabel: "Cafe\u{301}")
        #expect(captured == normalized)
        let savedLabel = try #require(captured.materials.first?.label)
        let suppliedLabel = try #require(normalized.materials.first?.label)
        #expect(!savedLabel.utf8.elementsEqual(suppliedLabel.utf8))
        try assertUnknown(db, sql: sql, scope: scope, generation: generation, snapshot: normalized)
        let alias = snapshot(id: "target\0suffix", prompt: prompt, date: time)
        try assertUnknown(db, sql: sql, scope: scope, generation: generation, snapshot: alias)

        // The SQL CAST keeps real TEXT with embedded NUL bytes, rather than
        // depending on a C-string-based Swift SQLite binder to preserve them.
        let longContent = Blob(bytes: Array(prompt.utf8) + [0] + Array("hidden".utf8))
        try sql.run("UPDATE messages SET content=CAST(? AS TEXT) WHERE id=?", longContent, captured.userID)
        #expect((try sql.scalar("SELECT CAST(content AS BLOB) FROM messages WHERE id=?", captured.userID)
                  as? Blob)?.bytes == longContent.bytes)
        try assertUnknown(db, sql: sql, scope: scope, generation: generation, snapshot: captured)
        try saveFixture(bridge, captured, prompt: prompt)
        let json = try #require(try sql.scalar("SELECT CAST(metadata AS BLOB) FROM messages WHERE id=?",
                                               captured.userID) as? Blob)
        let longMetadata = Blob(bytes: json.bytes + [0, 32])
        try sql.run("UPDATE messages SET metadata=CAST(? AS TEXT) WHERE id=?", longMetadata, captured.userID)
        try assertUnknown(db, sql: sql, scope: scope, generation: generation, snapshot: captured)
        try saveFixture(bridge, captured, prompt: prompt)
        let longEvent = Blob(bytes: Array(event.id.uuidString.utf8) + [0, 32])
        try sql.run("""
            UPDATE point_task_log SET event_id=CAST(? AS TEXT)
            WHERE session_id=? AND request_id=? AND kind='request'
            """, longEvent, chat, captured.requestID)
        try assertUnknown(db, sql: sql, scope: scope, generation: generation, snapshot: captured)
    }

    @Test("A shared assistant reference never lends stored API or file facts to both requests")
    func ambiguousAssistantPreservesOwnEventsOnly() throws {
        let scratch = try TestDatabaseScratch.directory("point-saved-owner-assistant")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: project, name: "Synthetic", path: project)
        try db.insertSession(id: chat, projectId: project, title: "Synthetic", directory: project)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: project,
                                                                 workspaceRoot: project))
        let first = snapshot(id: "target", prompt: prompt, date: time)
        let next = snapshot(id: "next", prompt: "Second request", date: time.addingTimeInterval(1),
                            assistantID: first.assistantID)
        try saveFixture(bridge, first, prompt: prompt)
        let attempt = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: time))
        let recorded = try #require(RecordedLocalPreparationAttempts([attempt]))
        let reply = Message(id: first.assistantID, role: .assistant, content: "Statement only",
                            isFinished: true, recordedLocalPreparationAttempts: recorded)
        try #require(bridge.saveMessageReportingFailure(reply, sessionId: chat))
        try seedJournal(sql, assistantID: first.assistantID)
        let owned = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: first))
        #expect(owned.preparations == recorded)
        #expect(owned.files?.rows.count == 1)

        try saveFixture(bridge, next, prompt: "Second request")
        let before = try #require(try db.pointEvents(scope: scope, generation: generation))
        try sql.execute("PRAGMA query_only = ON")
        let writes = sql.totalChanges
        let a = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: first))
        let b = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: next))
        #expect(a.events == owned.events)
        #expect(b.events.map(\.kind) == [.request])
        #expect(a.preparations == nil && a.files == nil)
        #expect(b.preparations == nil && b.files == nil)
        #expect(try db.pointEvents(scope: scope, generation: generation) == before)
        #expect(sql.totalChanges == writes)
    }

    private func seedJournal(_ sql: Connection, assistantID: String) throws {
        let table = ProjectTableNamespace.tableName(projectID: project, base: "undo_stack")
        try sql.execute("""
            CREATE TABLE "\(table)" (session_id TEXT, action_type TEXT, target_path TEXT,
                           created_at INTEGER, metadata TEXT, can_undo INTEGER)
            """)
        let prior = String(repeating: "1", count: 40)
        let later = String(repeating: "2", count: 40)
        let metadata = #"{"messageId":"\#(assistantID)","beforeBlob":"\#(prior)","afterBlob":"\#(later)"}"#
        try sql.run("""
            INSERT INTO "\(table)" VALUES (?, 'edit_file', ?, 1704067200, ?, 1)
            """, chat, project + "/Synthetic.swift", metadata)
    }

    private func assertUnknown(_ db: DatabaseManager, sql: Connection, scope: PassiveRecordedFileJournalScope,
                               generation: DatabaseStartupReadReceipt, snapshot: PointRequestSnapshot) throws {
        try sql.execute("PRAGMA query_only = ON")
        let writes = sql.totalChanges
        #expect(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: snapshot) == nil)
        #expect(sql.totalChanges == writes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        try sql.execute("PRAGMA query_only = OFF")
    }

    private func snapshot(id: String, prompt: String, date: Date,
                          assistantID: String? = nil, materialLabel: String? = nil) -> PointRequestSnapshot {
        let materials = materialLabel.map {
            [PointRequestSnapshot.Material(key: "material-id", label: $0, fingerprint: "synthetic", status: .added)]
        } ?? []
        return .init(requestID: id, userID: "u-" + id, assistantID: assistantID ?? "a-" + id, mode: .pointContext,
              recordedAt: date, sessionID: chat, projectRoot: project, prompt: prompt,
              materials: materials, sources: [], omitted: 0)
    }

    private func saveFixture(_ bridge: DatabaseBridge, _ capture: PointRequestSnapshot, prompt: String,
                             includeCapture: Bool = true, role: MessageRole = .user) throws {
        var info = MessageSendInfo(sentAt: capture.recordedAt)
        info.pointRequest = includeCapture ? capture : nil
        let row = Message(id: capture.userID, role: role, content: prompt, isFinished: true, sendInfo: info)
        try #require(bridge.saveMessageReportingFailure(row, sessionId: chat))
    }

    private func checkUnavailable(_ db: DatabaseManager, sql: Connection, scope: PassiveRecordedFileJournalScope,
                                  generation: DatabaseStartupReadReceipt, stale: [PointRequestSnapshot],
                                  neighbor: PointRequestSnapshot, neighborEvents: [PointTaskEvent],
                                  log: [PointTaskEvent]) throws {
        try sql.execute("PRAGMA query_only = ON")
        let writes = sql.totalChanges
        for snapshot in stale {
            #expect(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: snapshot) == nil)
        }
        let unrelated = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: neighbor))
        #expect(unrelated.events == neighborEvents)
        #expect(try db.pointEvents(scope: scope, generation: generation) == log)
        #expect(sql.totalChanges == writes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        try sql.execute("PRAGMA query_only = OFF")
    }
}
