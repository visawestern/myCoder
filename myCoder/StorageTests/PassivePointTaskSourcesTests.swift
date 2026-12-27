import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Verified embedded point-request source references")
struct PassivePointTaskSourcesTests {
    private let root = "/synthetic-point-sources"
    private let t = Date(timeIntervalSince1970: 1_704_067_200)

    @Test("Only exact same-scope recorded events survive forged, foreign or duplicate embedded references")
    func exactCapturedSources() throws {
        let scratch = try TestDatabaseScratch.directory("passive-point-source-owner")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: root, name: "Synthetic", path: root)
        let otherRoot = root + "/elsewhere"
        try db.insertProject(id: otherRoot, name: "Other project", path: otherRoot)
        for (chat, project) in [("A", root), ("B", root), ("C", otherRoot)] {
            try db.insertSession(id: chat, projectId: project, title: chat, directory: project)
            _ = try save(bridge, chat: chat, project: project, request: "prior", date: t)
        }
        let a = try scope("A", root)
        let b = try scope("B", root)
        let c = try scope("C", otherRoot)
        let first = try note(db, scope: a, generation: generation, detail: "Original note")
        let second = try note(db, scope: a, generation: generation, detail: "Second note")
        let duplicated = try note(db, scope: a, generation: generation, detail: "Repeated reference")
        let actual = try note(db, scope: a, generation: generation, detail: "Caf\u{e9}")
        let foreignChat = try note(db, scope: b, generation: generation, detail: "Other chat note")
        let foreignProject = try note(db, scope: c, generation: generation, detail: "Other project note")
        let altered = PointTaskEvent(id: actual.id, requestID: actual.requestID, sourceID: actual.sourceID,
            kind: actual.kind, detail: "Cafe\u{301}", occurredAt: actual.occurredAt, recordedAt: actual.recordedAt)
        #expect(altered == actual && !altered.detail.utf8.elementsEqual(actual.detail.utf8))
        let wrongPair = PointTaskEvent(requestID: "prior", sourceID: "local", kind: .constraint,
            detail: "Malformed imported pair", occurredAt: Date())
        try insert(sql, wrongPair, user: "u-prior-B", assistant: "a-prior-A")
        let wrongSource = PointTaskEvent(requestID: "prior", sourceID: "unrecorded-source", kind: .constraint,
            detail: "Malformed imported source", occurredAt: Date())
        try insert(sql, wrongSource, user: "u-prior-A", assistant: "a-prior-A")
        let captured = [foreignChat, second, altered, duplicated, foreignProject, wrongPair,
                        duplicated, wrongSource, first]
        let current = try save(bridge, chat: "A", project: root, request: "target", date: Date(), sources: captured)

        try sql.execute("PRAGMA query_only = ON")
        let writes = sql.totalChanges
        let details = try #require(try db.pointTaskDetails(scope: a, generation: generation, snapshot: current))
        #expect(details.verifiedSources.map(\.id) == [second.id, first.id])
        #expect(details.verifiedSources == [second, first])
        #expect(details.events.map(\.kind) == [.request])
        #expect(details.preparations == nil && details.files == nil)
        #expect(try db.pointTaskDetails(scope: b, generation: generation, snapshot: current) == nil)
        #expect(sql.totalChanges == writes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private func scope(_ chat: String, _ project: String) throws -> PassiveRecordedFileJournalScope {
        try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: project, workspaceRoot: project))
    }

    private func save(_ bridge: DatabaseBridge, chat: String, project: String, request: String,
                      date: Date, sources: [PointTaskEvent] = []) throws -> PointRequestSnapshot {
        let prompt = "Synthetic request " + request
        let snapshot = PointRequestSnapshot(requestID: request, userID: "u-" + request + "-" + chat,
            assistantID: "a-" + request + "-" + chat, mode: .pointContext, recordedAt: date,
            sessionID: chat, projectRoot: project, prompt: prompt,
            materials: [], sources: sources, omitted: 0)
        var info = MessageSendInfo(sentAt: date)
        info.pointRequest = snapshot
        let user = Message(id: snapshot.userID, role: .user, content: prompt, isFinished: true, sendInfo: info)
        try #require(bridge.saveMessageReportingFailure(user, sessionId: chat))
        return snapshot
    }

    private func note(_ db: DatabaseManager, scope: PassiveRecordedFileJournalScope,
                      generation: DatabaseStartupReadReceipt, detail: String) throws -> PointTaskEvent {
        try db.addPointNote(scope: scope, generation: generation, requestID: "prior",
                            kind: .constraint, detail: detail)
    }

    private func insert(_ sql: Connection, _ event: PointTaskEvent, user: String, assistant: String) throws {
        let payload = Blob(bytes: Array(try JSONEncoder().encode(event)))
        try sql.run("""
            INSERT INTO point_task_log(event_id,session_id,project_root,request_id,user_id,assistant_id,kind,observed,payload)
            VALUES (?, 'A', ?, ?, ?, ?, ?, ?, ?)
            """, event.id.uuidString, root, event.requestID, user, assistant,
            event.kind.rawValue, event.occurredAt.timeIntervalSince1970, payload)
    }
}
