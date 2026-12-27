import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Request-scoped recorded file journal")
struct PointRequestJournalIsolationTests {
    @Test("Recent foreign or ambiguous candidates cannot hide an older proven operation")
    func exactSourceBeforeCap() throws {
        let fixture = try Fixture()
        try fixture.insert(path: "owned.swift", date: 1, metadata: fixture.ownMetadata)
        try fixture.insert(path: "escaped.swift", date: 2, metadata: fixture.escapedMetadata)
        try fixture.insert(path: "foreign-chat.swift", date: 3, metadata: fixture.ownMetadata, chat: "B")
        for i in 0..<64 {
            try fixture.insert(path: "ambiguous-\(i).swift", date: Int64(100 + i),
                               metadata: fixture.ambiguousMetadata)
            try fixture.insert(path: "other-\(i).swift", date: Int64(200 + i), metadata: fixture.otherMetadata)
        }
        try fixture.insert(path: "bad-json.swift", date: 300, metadata: "{\"messageId\":")
        try fixture.sql.execute("PRAGMA query_only = ON")
        let generic = try #require(try fixture.db.readPassiveRecordedFileJournal(
            scope: fixture.scope, expectedGeneration: fixture.generation))
        #expect(generic.rows.count == 50 && generic.hasEarlierRecords)
        #expect(!generic.rows.contains { ["owned.swift", "escaped.swift"].contains($0.displayPath) })
        let files = try fixture.files()
        #expect(files.rows.map(\.displayPath) == ["escaped.swift", "owned.swift"])
        #expect(files.rows.allSatisfy {
            $0.messageID?.utf8.elementsEqual(fixture.snapshot.assistantID.utf8) == true
                && $0.sourceRole == .assistant && $0.change != nil
        })
        #expect(!files.hasEarlierRecords && !files.hasOmittedPaths)
        #expect(try fixture.db.readPassiveRequestFileJournal(scope: fixture.foreign,
            expectedGeneration: fixture.generation, assistantID: fixture.snapshot.assistantID) == nil)
        #expect(try fixture.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Only exact-source operations consume output cap; exhausting inspection is reported as incomplete")
    func scopedBounds() throws {
        let fixture = try Fixture()
        for i in 0..<51 {
            try fixture.insert(path: "valid-\(i).swift", date: Int64(i + 1), metadata: fixture.ownMetadata)
        }
        try fixture.sql.execute("PRAGMA query_only = ON")
        let fifty = try fixture.files()
        #expect(fifty.rows.count == 50 && fifty.hasEarlierRecords && !fifty.hasOmittedPaths)
        #expect(fifty.rows.first?.displayPath == "valid-50.swift")
        #expect(fifty.rows.last?.displayPath == "valid-1.swift")
        try fixture.sql.execute("PRAGMA query_only = OFF")
        for i in 0..<513 {
            try fixture.insert(path: "uncertain-\(i).swift", date: Int64(100 + i),
                               metadata: fixture.ambiguousMetadata)
        }
        try fixture.sql.execute("PRAGMA query_only = ON")
        let bounded = try fixture.files()
        #expect(bounded.rows.isEmpty)
        #expect(!bounded.hasEarlierRecords && bounded.hasOmittedPaths)
        #expect(try fixture.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private struct Fixture {
        let root: String
        let db: DatabaseManager
        let sql: Connection
        let scope: PassiveRecordedFileJournalScope
        let foreign: PassiveRecordedFileJournalScope
        let generation: DatabaseStartupReadReceipt
        let table: String
        let snapshot: PointRequestSnapshot
        let ownMetadata: String
        let otherMetadata: String
        let escapedMetadata: String
        let ambiguousMetadata: String

        init() throws {
            let root = "/synthetic-point-file-journal"
            self.root = root
            let db = DatabaseManager.createInMemory()
            self.db = db
            let sql = try #require(db.db)
            self.sql = sql
            generation = try #require(db.startupReadReceipt)
            scope = try #require(PassiveRecordedFileJournalScope(sessionID: "A", projectRoot: root, workspaceRoot: root))
            foreign = try #require(PassiveRecordedFileJournalScope(sessionID: "B", projectRoot: root, workspaceRoot: root))
            try db.insertProject(id: root, name: "Test", path: root)
            for chat in ["A", "B"] {
                try db.insertSession(id: chat, projectId: root, title: chat, directory: root)
            }
            let ownID = "r\u{00e9}ponse", otherID = "re\u{0301}ponse"
            #expect(!ownID.utf8.elementsEqual(otherID.utf8))
            let snapshot = PointRequestSnapshot(requestID: "test", userID: "request", assistantID: ownID,
                mode: .pointContext, recordedAt: Date(), sessionID: "A", projectRoot: root,
                prompt: "Synthetic", materials: [], sources: [], omitted: 0)
            self.snapshot = snapshot
            let bridge = DatabaseBridge(db: db)
            var info = MessageSendInfo(modelID: "test", sentAt: Date())
            info.pointRequest = snapshot
            try #require(bridge.saveMessageReportingFailure(Message(id: snapshot.userID, role: .user,
                content: "Synthetic", isFinished: true, sendInfo: info), sessionId: "A"))
            try #require(bridge.saveMessageReportingFailure(Message(id: ownID, role: .assistant,
                content: "Saved assistant", isFinished: true), sessionId: "A"))
            try db.insertMessage(id: otherID, sessionId: "A", role: "assistant", content: "Other assistant")
            let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
            self.table = table
            try sql.execute("""
                CREATE TABLE "\(table)" (session_id TEXT, action_type TEXT, target_path TEXT,
                    created_at INTEGER, metadata TEXT, can_undo INTEGER)
                """)
            let v1 = String(repeating: "1", count: 40), v2 = String(repeating: "2", count: 40)
            let tail = #""beforeBlob":"\#(v1)","afterBlob":"\#(v2)""#
            ownMetadata = #"{"messageId":"\#(ownID)",\#(tail)}"#
            otherMetadata = #"{"messageId":"\#(otherID)",\#(tail)}"#
            escapedMetadata = #"{"message\u0049d":"r\u00e9ponse",\#(tail)}"#
            ambiguousMetadata = #"{"messageId":"r\u00e9ponse","message\u0049d":"re\u0301ponse",\#(tail)}"#
        }

        func insert(path: String, date: Int64, metadata: String, chat: String = "A") throws {
            try sql.run("INSERT INTO \"\(table)\" VALUES (?,'edit_file',?,?,?,1)",
                        chat, root + "/" + path, date, metadata)
        }

        func files() throws -> PassiveRecordedFileJournal {
            let details = try #require(try db.pointTaskDetails(scope: scope, generation: generation, snapshot: snapshot))
            return try #require(details.files)
        }
    }
}
