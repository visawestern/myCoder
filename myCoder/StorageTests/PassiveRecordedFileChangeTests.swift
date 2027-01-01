import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Stored journal content evidence")
struct PassiveRecordedFileChangeTests {
    @Test("Only successful byte changes leave a pair of opaque identities, preserving attribution and rollback")
    func bytesAndRollback() throws {
        let fm = FileManager.default
        let dir = TestDatabaseScratch.runnerRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: dir.path)
            try? fm.removeItem(at: dir)
        }
        let manager = try ProjectUndoManager(projectPath: dir.path)
        let url = dir.appendingPathComponent("Hint.swift")
        try manager.db.insertSession(id: "a", title: "Sample", directory: dir.path)
        let body = "Test 🚲\n"
        try manager.writeUTF8WithUndo(body, operation: "write_file", fileURL: url, sessionId: "a", messageId: "answer-1")
        try manager.writeUTF8WithUndo(body, operation: "write_file", fileURL: url, sessionId: "a", messageId: "answer-2")
        try manager.writeUTF8WithUndo("next", operation: "edit_file", fileURL: url, sessionId: "a", messageId: "answer-3")
        let missing = dir.appendingPathComponent("absent/child")
        #expect(throws: (any Error).self) {
            try manager.writeUTF8WithUndo("never", operation: "write_file", fileURL: missing, sessionId: "a", messageId: "failed")
        }
        let rows = try manager.history(sessionId: "a")
        #expect(rows.count == 3)
        let metadata = try manager.db.db.prepare("SELECT metadata FROM \"\(manager.db.tablePrefix)_undo_stack\" ORDER BY rowid")
        let result = try SQLiteSafeQuery.rows(metadata).map { row in
            let value = try #require(row.first as? String)
            #expect(!value.contains("Test") && !value.contains("next"))
            return try JSONDecoder().decode([String: String].self, from: Data(value.utf8))
        }
        #expect(result.count == 3)
        #expect(result[0]["beforeBlob"] == String(repeating: "0", count: 40))
        #expect(result[0]["afterBlob"] == PassiveRecordedFileChange.blobID(Data(body.utf8)))
        #expect(result[1] == ["messageId": "answer-2"])
        #expect(result[2]["beforeBlob"] == result[0]["afterBlob"])
        #expect(result[2]["afterBlob"] == PassiveRecordedFileChange.blobID(Data("next".utf8)))
        let edit = try #require(rows.first { $0.messageId == "answer-3" })
        try manager.undoEntry(id: edit.id)
        #expect(try String(contentsOf: url, encoding: .utf8) == body)
    }

    @Test("Malformed, duplicated, absent, no-op or ambiguous blob records cannot establish a transition")
    func invalidMetadata() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let root = "/synthetic-journal"
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: "a", projectRoot: root, workspaceRoot: root))
        try db.insertProject(id: root, name: "Test", path: root)
        try db.insertSession(id: "a", projectId: root, title: "A", directory: root)
        try db.insertMessage(id: "answer", sessionId: "a", role: "assistant", content: "PRIVATE")
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        try sql.execute("""
            CREATE TABLE "\(table)" (session_id TEXT, action_type TEXT, target_path TEXT, created_at INTEGER,
                                        metadata TEXT, can_undo INTEGER)
            """)
        let v1 = String(repeating: "1", count: 40)
        let v2 = String(repeating: "2", count: 40)
        let valid = #""messageId":"answer","beforeBlob":"\#(v1)","afterBlob":"\#(v2)""#
        let fields = [valid, valid + #","after\u0042lob":"\#(v2)""#, valid + ",",
                      valid.replacingOccurrences(of: v2, with: v1), valid.replacingOccurrences(of: v1, with: "1"),
                      valid.replacingOccurrences(of: v2, with: String(repeating: "0", count: 40)),
                      valid.replacingOccurrences(of: v2, with: String(repeating: "g", count: 40))]
        for (n, field) in fields.enumerated() {
            try sql.run("INSERT INTO \"\(table)\" VALUES ('a','edit_file',?,1704067200,?,1)",
                        [root + "/\(n).swift", "{" + field + "}"])
        }
        try sql.execute("PRAGMA query_only = ON")
        let generation = try #require(db.startupReadReceipt)
        let journal = try #require(try db.readPassiveRecordedFileJournal(scope: scope, expectedGeneration: generation))
        #expect(journal.rows.count == fields.count)
        #expect(journal.rows.filter { $0.change != nil }.map(\.displayPath) == ["0.swift"])
        #expect(journal.rows.last?.change == PassiveRecordedFileChange(before: v1, after: v2))
        #expect(journal.rows.last?.messageID == "answer")
    }
}
