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

        // Hold only the writer slot. Readers, including history bookkeeping,
        // must stay available while a second connection refuses the save.
        let writer = try #require(fixture.db.db)
        let journalMode = try writer.scalar("PRAGMA journal_mode = WAL") as? String
        try #require(journalMode?.lowercased() == "wal")
        let locker = try Connection(fixture.path)
        locker.busyTimeout = 0
        try locker.execute("BEGIN IMMEDIATE")
        #expect(try writer.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 1)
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

    @Test("A message ID already used in another chat leaves only the failed chat unsaved")
    func collidingMessageIsVisibleButNotAcknowledged() throws {
        let fixture = try makeFixture()
        defer { cleanup(fixture.home) }
        let store = fixture.store
        try fixture.db.insertProject(id: "fixture-project", name: "Fixture", path: fixture.home.path)
        for session in ["chat-a", "chat-b"] {
            try fixture.db.insertSession(id: session, projectId: "fixture-project", title: session,
                                         directory: fixture.home.path)
        }
        store.currentSessionID = "chat-a"
        store.append(Message(id: "duplicate", role: .user, content: "owner"), to: "chat-a")
        #expect(!store.hasUnsavedHistoryChanges)

        store.currentSessionID = "chat-b"
        store.append(Message(id: "duplicate", role: .user, content: "not saved"), to: "chat-b")
        #expect(store.messages.first?.content == "not saved")
        #expect(store.hasUnsavedHistoryChanges)
        #expect(try fixture.db.query("SELECT session_id FROM messages WHERE id = 'duplicate'").first?.first as? String
                == "chat-a")

        store.currentSessionID = "chat-a"
        #expect(store.messages.first?.content == "owner")
        #expect(!store.hasUnsavedHistoryChanges)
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

        feed.loadFromDatabase(sessionId: session)
        #expect(feed.message(id: id)?.content == "new unsaved body")
        #expect(feed.hasUnsavedHistoryChanges)
        feed.resetToTail(sessionId: session)
        #expect(feed.message(id: id)?.content == "new unsaved body")
        let extra = (0..<(feed.maxVisible + feed.pruneBuffer)).map {
            Message(id: "extra-\($0)", role: .user, content: "later")
        }
        feed.feeds[session]?.messages.append(contentsOf: extra)
        feed.pruneIfNeeded()
        #expect(feed.message(id: id)?.content == "new unsaved body")
        #expect(feed.hasUnsavedHistoryChanges)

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

    @Test("A refused delete neither hides the message nor clears its unsaved warning")
    func failedDeleteRetainsUnsavedMessageUntilCommit() throws {
        let fixture = try makeFixture()
        defer { cleanup(fixture.home) }
        let store = fixture.store
        store.currentSessionID = "chat-a"
        let id = "delete-target"
        store.append(Message(id: id, role: .user, content: "original"), to: "chat-a")
        try fixture.db.exec("""
            CREATE TRIGGER refuse_change BEFORE UPDATE ON messages WHEN NEW.id = 'delete-target'
            BEGIN SELECT RAISE(ABORT, 'refused edit'); END
            """)
        try fixture.db.exec("""
            CREATE TRIGGER refuse_delete BEFORE DELETE ON messages WHEN OLD.id = 'delete-target'
            BEGIN SELECT RAISE(ABORT, 'refused delete'); END
            """)
        store.update(id: id) { $0.content = "local edit" }
        #expect(store.hasUnsavedHistoryChanges)
        #expect(!store.remove(id: id))
        #expect(store.hasUnsavedHistoryChanges)
        #expect(store.message(id: id)?.content == "local edit")
        #expect(try fixture.db.query("SELECT content FROM messages WHERE id = 'delete-target'").first?.first as? String == "original")
        try fixture.db.exec("DROP TRIGGER refuse_delete")
        #expect(store.remove(id: id))
        #expect(!store.hasUnsavedHistoryChanges)
        #expect(store.message(id: id) == nil)
        #expect(try fixture.db.query("SELECT id FROM messages WHERE id = 'delete-target'").isEmpty)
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
