import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Navigator positions belong to one chat")
struct MessageNavigatorOwnershipTests {
    @Test func foreignAndAbsentMessageNeverProduceAWindow() throws {
        let (db, bridge) = try fixture()
        for id in ["foreign", "absent"] {
            let position = try db.messagePosition(sessionId: "chat-a", messageID: id)
            let hasWindow = bridge.loadMessageWindow(sessionId: "chat-a", messageID: id, before: 2, after: 2) != nil
            #expect(position == nil)
            #expect(!hasWindow)
        }
        #expect(try db.messagePosition(sessionId: "chat-b", messageID: "z0") == nil)
        #expect(try db.messagePosition(sessionId: "chat-b", messageID: "foreign") == 0)
    }

    @Test func validRankAndWindowUseCreationTimeThenRowID() throws {
        let (db, bridge) = try fixture()
        let oldest = try #require(bridge.loadMessageWindow(sessionId: "chat-a", messageID: "first", before: 2, after: 0))
        #expect(oldest.startIndex == 0)
        #expect(oldest.messages.map(\.id) == ["first"])
        let rank = try db.messagePosition(sessionId: "chat-a", messageID: "m2")
        #expect(rank == 3)
        let middle = try #require(bridge.loadMessageWindow(sessionId: "chat-a", messageID: "m2", before: 1, after: 1))
        #expect(middle.startIndex == 2)
        #expect(middle.messages.map(\.id) == ["a1", "m2", "b3"])
        #expect(middle.hasOlder && !middle.hasNewer)

        // Foreign and newer same-second rows cannot change the target rank.
        let sql = try #require(db.db)
        try db.insertMessage(id: "later", sessionId: "chat-a", role: "user", content: "newer same second")
        try db.insertMessage(id: "foreign-older", sessionId: "chat-b", role: "user", content: "other chat")
        try sql.execute("UPDATE messages SET created_at = 120 WHERE id IN ('later', 'foreign-older')")
        let after = try #require(bridge.loadMessageWindow(sessionId: "chat-a", messageID: "m2", before: 1, after: 1))
        #expect(after.startIndex == middle.startIndex)
        #expect(after.messages.map(\.id) == middle.messages.map(\.id))
        #expect(after.hasOlder && after.hasNewer)
    }

    private func fixture() throws -> (DatabaseManager, DatabaseBridge) {
        let db = DatabaseManager(inMemory: true)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA foreign_keys = ON")
        try db.insertProject(id: "fixture-project", name: "Fixture", path: "/synthetic-navigator")
        try db.insertSession(id: "chat-a", projectId: "fixture-project", title: "A", directory: "/synthetic-navigator")
        try db.insertSession(id: "chat-b", projectId: "fixture-project", title: "B", directory: "/synthetic-navigator")
        for id in ["z0", "a1", "m2", "first", "b3"] {
            try db.insertMessage(id: id, sessionId: "chat-a", role: "user", content: "synthetic \(id)")
        }
        try db.insertMessage(id: "foreign", sessionId: "chat-b", role: "assistant", content: "another chat")
        try sql.execute("UPDATE messages SET created_at = CASE id WHEN 'first' THEN 100 ELSE 120 END")
        return (db, DatabaseBridge(db: db))
    }
}
