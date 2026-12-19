import Foundation
import SQLite
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MessageStorePersistenceFailureTests {
    @Test("A busy SQLite file leaves the send input visible but warns only its chat")
    func busySaveIsVisibleForOnlyTheOwningChat() throws {
        let fixture = try makeFixture()
        defer { cleanup(fixture.home) }
        let feed = fixture.store
        let session = "chat-a"
        let draft = Message(id: "draft", role: .user, content: "unsaved user text")
        feed.currentSessionID = session
        feed.append(Message(id: "old", role: .user, content: "already saved"), to: session)
        #expect(!feed.hasUnsavedHistoryChanges)

        let locker = try Connection(fixture.path)
        try locker.execute("BEGIN EXCLUSIVE")
        let errors = Mutex<[String]>([])
        AppLog.$failureSink.withValue({ line in errors.withLock { $0.append(line) } }) {
            feed.append(draft, to: session)
        }
        try locker.execute("ROLLBACK")

        #expect(feed.message(id: draft.id)?.content == draft.content)
        #expect(feed.hasUnsavedHistoryChanges)
        let log = errors.withLock { $0 }
        #expect(log.count == 1)
        #expect(log.first?.contains("Save message to chat history") == true)
        #expect(log.first?.contains("locked") == true)
        #expect(try fixture.db.query("SELECT content FROM messages WHERE id = 'draft'").isEmpty)
        #expect(try fixture.db.query("SELECT content FROM messages WHERE id = 'old'").first?.first as? String == "already saved")

        feed.currentSessionID = "chat-b"
        #expect(!feed.hasUnsavedHistoryChanges)
        feed.currentSessionID = session
        #expect(feed.hasUnsavedHistoryChanges)
    }

    @Test("A failed final part rolls back previous body and parts and displays an unsaved notice")
    func failedFinalSaveKeepsPriorDurablePayload() throws {
        let fixture = try makeFixture()
        defer { cleanup(fixture.home) }
        let feed = fixture.store
        let session = "chat-a"
        let id = "fixture-assistant"
        feed.currentSessionID = session
        feed.append(Message(id: id, role: .assistant, content: "old body", isStreaming: true,
                            parts: [.text("old part")]), to: session)
        try fixture.db.exec("""
            CREATE TRIGGER fixture_reject_part BEFORE INSERT ON message_parts
            WHEN NEW.content = 'blocked late part'
            BEGIN SELECT RAISE(ABORT, 'synthetic part write failure'); END
            """)
        feed.update(id: id) { message in
            message.content = "new unsaved body"
            message.parts = [.text("blocked late part")]
            message.isFinished = true
            message.setStreaming(false)
        }

        #expect(feed.message(id: id)?.content == "new unsaved body")
        #expect(feed.message(id: id)?.isFinished == true)
        #expect(feed.hasUnsavedHistoryChanges)
        #expect(try fixture.db.query("SELECT content FROM messages WHERE id = 'fixture-assistant'").first?.first as? String == "old body")
        #expect(try fixture.db.query("SELECT content FROM message_parts WHERE message_id = 'fixture-assistant'").first?.first as? String == "old part")
        feed.append(Message(id: "unrelated", role: .user, content: "other successful message"), to: session)
        #expect(feed.hasUnsavedHistoryChanges, "A different successful write must not clear the failed message.")

        // Explicitly update the same message after removing the test fault.
        // The production warning does not schedule a retry.
        try fixture.db.exec("DROP TRIGGER fixture_reject_part")
        feed.update(id: id) { message in
            message.content = "edited and saved"
            message.parts = [.text("saved part")]
        }
        #expect(!feed.hasUnsavedHistoryChanges)
        #expect(try fixture.db.query("SELECT content FROM messages WHERE id = 'fixture-assistant'").first?.first as? String == "edited and saved")
        #expect(try fixture.db.query("SELECT content FROM message_parts WHERE message_id = 'fixture-assistant'").first?.first as? String == "saved part")
    }

    private func makeFixture() throws -> (store: MessageStore, db: DatabaseManager, home: URL, path: String) {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("history-save-failure-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let path = home.appendingPathComponent("fixture.sqlite").path
        let db = DatabaseManager.createInMemory()
        let to = try Connection(path)
        let backup = try #require(db.db).backup(usingConnection: to)
        try backup.step()
        backup.finish()
        to.busyTimeout = 0
        db.db = to
        return (MessageStore(bridge: DatabaseBridge(db: db, projectHomeDirectory: home)), db, home, path)
    }

    private func cleanup(_ home: URL) {
        do { try FileManager.default.removeItem(at: home) }
        catch { Issue.record("Could not remove synthetic SQLite fixture: \(error)") }
    }
}
