import Foundation
import MyCoderStorageTestSupport
import SQLite
import Synchronization
import Testing
import MyCoderCore
import MyCoderStorage

@Suite("Deleting a message and its parts is atomic", .timeLimit(.minutes(1)))
struct AtomicMessageDeleteTests {
    @Test("A refusal to delete the body preserves the body and its parts")
    func aFailureAfterThePartsStepRollsBackTheWholeDeletion() throws {
        let home = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("atomic-delete-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: home) }
            catch { Issue.record("Could not remove the test fixture: \(error)") }
        }
        let db = DatabaseManager.createInMemory()
        let file = try Connection(home.appendingPathComponent("fixture.sqlite").path)
        let backup = try #require(db.db).backup(usingConnection: file)
        try backup.step()
        backup.finish()
        db.db = file
        for id in ["tested", "control"] {
            try db.insertMessage(id: id, sessionId: "synthetic-chat", role: "assistant", content: "prior \(id) body")
            try db.insertMessagePart(id: "part-\(id)", messageId: id, type: "text",
                                     content: "prior \(id) part", sequenceOrder: 0)
        }
        try db.exec("""
            CREATE TRIGGER refuse_body_delete BEFORE DELETE ON messages
            WHEN OLD.id = 'tested'
            BEGIN SELECT RAISE(ABORT, 'synthetic body delete refusal'); END
            """)

        do {
            try db.deleteMessage(id: "tested")
            Issue.record("The database must not report successful deletion.")
        } catch {
            #expect(String(describing: error).contains("synthetic body delete refusal"))
        }
        #expect(try db.query("SELECT content FROM messages WHERE id = 'tested'").first?.first as? String == "prior tested body")
        #expect(try db.getMessageParts(messageId: "tested").map(\.content) == ["prior tested part"])

        // The bridge reports the refusal both to its caller and the log.
        let log = Mutex<[String]>([])
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        AppLog.$failureSink.withValue({ text in log.withLock { $0.append(text) } }) {
            #expect(!bridge.deleteMessage(id: "tested"))
        }
        #expect(log.withLock { $0 }.count == 1)
        #expect(log.withLock { $0 }.first?.contains("synthetic body delete refusal") == true)
        #expect(try db.getMessageParts(messageId: "tested").map(\.content) == ["prior tested part"])
        #expect(try db.getMessageParts(messageId: "control").map(\.content) == ["prior control part"])

        // This is a new explicit operation, not an automatic retry.
        try db.exec("DROP TRIGGER refuse_body_delete")
        try db.deleteMessage(id: "tested")
        #expect(try db.query("SELECT content FROM messages WHERE id = 'tested'").isEmpty)
        #expect(try db.getMessageParts(messageId: "tested").isEmpty)
        #expect(try db.query("SELECT content FROM messages WHERE id = 'control'").first?.first as? String == "prior control body")
    }
}
