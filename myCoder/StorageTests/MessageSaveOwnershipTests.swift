import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport
import MyCoderTestSupport

@Suite("Stored chat message ownership")
struct MessageSaveOwnershipTests {
    @Test("A colliding save cannot move a message or replace its parts")
    func deniedCrossChatWriteLeavesOwnerAndPayloadUnchanged() throws {
        let scratch = try TestDatabaseScratch.directory("message-save-ownership")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager.createInMemory()
        let path = scratch.appendingPathComponent("fixture.sqlite").path
        let writer = try Connection(path)
        let backup = try #require(db.db).backup(usingConnection: writer)
        try backup.step()
        backup.finish()
        db.db = writer
        defer { db.db = nil }
        let reader = try Connection(path, readonly: true)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
        try db.insertProject(id: "fixture-project", name: "Fixture", path: scratch.path)
        for session in ["owner", "other"] {
            try db.insertSession(id: session, projectId: "fixture-project", title: session, directory: scratch.path)
        }

        let row = Message(id: "same-id", role: .assistant, content: "owner text",
                          parts: [.text("owner part")], isFinished: true)
        #expect(bridge.saveMessageReportingFailure(row, sessionId: "owner"))
        let rowid = try reader.scalar("SELECT rowid FROM messages WHERE id = 'same-id'") as? Int64

        let errors = SendableBox<[String]>([])
        let collision = Message(id: row.id, role: .user, content: "foreign text",
                                parts: [.text("foreign part")], isFinished: true)
        let accepted = AppLog.$failureSink.withValue({ line in errors.mutate { $0.append(line) } }) {
            bridge.saveMessageReportingFailure(collision, sessionId: "other")
        }
        #expect(!accepted)
        #expect(errors.value.count == 1)
        #expect(errors.value.first?.contains("Save message to chat history") == true)
        #expect(try reader.scalar("SELECT session_id FROM messages WHERE id = 'same-id'") as? String == "owner")
        #expect(try reader.scalar("SELECT content FROM messages WHERE id = 'same-id'") as? String == "owner text")
        #expect(try reader.scalar("SELECT content FROM message_parts WHERE message_id = 'same-id'") as? String == "owner part")

        // Same-owner updates must remain idempotent and retain the row's position.
        var updated = row
        updated.content = "owner update"
        updated.parts = [.text("owner new part")]
        #expect(bridge.saveMessageReportingFailure(updated, sessionId: "owner"))
        #expect(try reader.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 1)
        #expect(try reader.scalar("SELECT rowid FROM messages WHERE id = 'same-id'") as? Int64 == rowid)
        #expect(try reader.scalar("SELECT content FROM messages WHERE id = 'same-id'") as? String == "owner update")
        #expect(try reader.scalar("SELECT content FROM message_parts WHERE message_id = 'same-id'") as? String == "owner new part")
    }
}
