import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("A local reload preserves unacknowledged history")
struct UnsavedLocalReloadTests {
    @Test func reloadPreservesOnlyTheFailedAnswerAndDoesNotRepairItsOldCopy() throws {
        let db = DatabaseManager(inMemory: true)
        let connection = try #require(db.db)
        try connection.execute("PRAGMA foreign_keys = ON")
        try db.insertProject(id: "fixture", name: "Fixture", path: "/synthetic-reload")
        for id in ["chat-a", "chat-b"] {
            try db.insertSession(id: id, projectId: "fixture", title: id, directory: "/synthetic-reload")
        }
        let bridge = ReloadBridge(db: db)
        let store = MessageStore(bridge: bridge)
        let id = "failed-answer"
        let old = Message(id: id, role: .assistant, content: "old body", parts: [.text("old part")], isFinished: false)
        let healthy = Message(id: "healthy", role: .assistant, content: "old clean body", isFinished: true)
        let crashed = Message(id: "crashed", role: .assistant, content: "previous real interruption", isFinished: false)
        for message in [old, healthy, crashed] {
            #expect(bridge.saveMessageReportingFailure(message, sessionId: "chat-a"))
        }
        store.currentSessionID = "chat-a"
        store.feeds["chat-a"] = MessageStore.SessionFeed(messages: [old, healthy, crashed])
        try connection.execute("""
            CREATE TRIGGER reject_fixture_part BEFORE INSERT ON message_parts
            WHEN NEW.content = 'blocked part'
            BEGIN SELECT RAISE(ABORT, 'synthetic history failure'); END;
            CREATE TABLE fixture_updates(message_id TEXT);
            CREATE TRIGGER observe_fixture_dirty AFTER UPDATE ON messages
            WHEN NEW.id = 'failed-answer'
            BEGIN INSERT INTO fixture_updates VALUES (NEW.id); END;
            """)
        store.update(id: id) { message in
            message.content = "retain this final answer"
            message.parts = [.text("blocked part")]
            message.isFinished = true
        }
        #expect(store.hasUnsavedHistoryChanges)
        try connection.execute("UPDATE messages SET content = 'clean refresh' WHERE id = 'healthy'")
        store.detach()
        store.loadFromDatabase(sessionId: "chat-b")
        #expect(!store.hasUnsavedHistoryChanges)
        store.detach()
        store.loadFromDatabase(sessionId: "chat-a")

        let projected = store.message(id: id)
        #expect(projected?.content == "retain this final answer")
        let shownParts = projected?.parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }
        #expect(shownParts == ["blocked part"])
        #expect(projected?.parts.count == 1)
        #expect(store.hasUnsavedHistoryChanges)
        #expect(store.message(id: "healthy")?.content == "clean refresh")
        let durable = try db.getMessagesBySession(sessionId: "chat-a")
        #expect(durable.first { $0.id == id }?.content == "old body")
        #expect(durable.first { $0.id == id }?.isFinished == false)
        #expect(durable.first { $0.id == "crashed" }?.isFinished == true)
        let unchangedParts = try db.getMessageParts(messageId: id).map(\.content)
        #expect(unchangedParts == ["old part"])
        let dirtyWrites = try connection.scalar("SELECT COUNT(*) FROM fixture_updates") as? Int64
        #expect(dirtyWrites == 0)

        try connection.execute("DROP TRIGGER reject_fixture_part")
        store.update(id: id) { $0.parts = [.text("explicitly saved part")] }
        #expect(!store.hasUnsavedHistoryChanges)
        let saved = try db.getMessagesBySession(sessionId: "chat-a").first { $0.id == id }
        #expect(saved?.content == "retain this final answer" && saved?.isFinished == true)
        try connection.execute("UPDATE messages SET content = 'later durable snapshot' WHERE id = 'failed-answer'")
        store.loadFromDatabase(sessionId: "chat-a")
        #expect(store.message(id: id)?.content == "later durable snapshot")
        #expect(!store.hasUnsavedHistoryChanges)
    }

    /// Delegates real reads and repairs to the in-memory store. The fixture's text-only
    /// writer exercises SQLite rollback without initializing the application's log settings.
    private final class ReloadBridge: MessagePersistenceReporting, InterruptedTurnRepairPersisting {
        let db: DatabaseManager
        let reader: DatabaseBridge
        init(db: DatabaseManager) { self.db = db; self.reader = DatabaseBridge(db: db) }
        func loadMessageTail(sessionId: String, take: Int?) -> [Message] { reader.loadMessageTail(sessionId: sessionId, take: take) }
        func messageCount(sessionId: String) -> Int { reader.messageCount(sessionId: sessionId) }
        func userMessageCountBefore(sessionId: String, index: Int) -> Int { reader.userMessageCountBefore(sessionId: sessionId, index: index) }
        func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry] { reader.loadNavigatorIndex(sessionId: sessionId) }
        func loadOlderPage(sessionId: String, beforeIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { ([], false) }
        func loadNewerPage(sessionId: String, afterIndex: Int, pageSize: Int) -> (messages: [Message], hasMore: Bool) { ([], false) }
        func loadMessageWindow(sessionId: String, messageID: String, before: Int, after: Int) -> MessageWindow? { nil }
        func deleteMessage(id: String) -> Bool {
            Issue.record("The fixture must not delete any message")
            return false
        }
        func saveMessage(_ message: Message, sessionId: String) { _ = saveMessageReportingFailure(message, sessionId: sessionId) }

        func saveMessageReportingFailure(_ message: Message, sessionId: String) -> Bool {
            do {
                try db.inTransaction {
                    try db.insertMessage(id: message.id, sessionId: sessionId, role: "assistant",
                                         content: message.content, isFinished: message.isFinished)
                    try db.deleteMessageParts(messageId: message.id)
                    for (offset, part) in message.parts.enumerated() {
                        guard case .text(let text) = part else { preconditionFailure("Fixture saves text parts only") }
                        try db.insertMessagePart(id: "\(message.id)-\(offset)", messageId: message.id,
                                                 type: "text", content: text, sequenceOrder: offset)
                    }
                }
                return true
            } catch {
                return false // Expected synthetic rejection; do not use the application logger.
            }
        }

        func persistInterruptedTurnRepair(_ repair: InterruptedTurnStorageRepair, sessionId: String) -> Bool {
            reader.persistInterruptedTurnRepair(repair, sessionId: sessionId)
        }
    }
}
