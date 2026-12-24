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

    @Test func limitedTailAndOlderPagesUseTheSameTotalOrder() throws {
        let (db, bridge) = try fixture()
        let tail = bridge.loadMessageTail(sessionId: "chat-a", take: 2)
        #expect(tail.map(\.id) == ["m2", "b3"])
        let position = try db.messagePosition(sessionId: "chat-a", messageID: "m2")
        let start = try #require(position)
        #expect(start == 3)

        // A newly appended same-second message does not move the previous
        // tail's first row. History above that boundary is still contiguous.
        try db.insertMessage(id: "newer", sessionId: "chat-a", role: "user", content: "later")
        let sql = try #require(db.db)
        try sql.execute("UPDATE messages SET created_at = 120 WHERE id = 'newer'")
        let recent = bridge.loadOlderPage(sessionId: "chat-a", beforeIndex: start, pageSize: 2)
        #expect(recent.messages.map(\.id) == ["z0", "a1"])
        #expect(recent.hasMore)
        let beginning = bridge.loadOlderPage(sessionId: "chat-a", beforeIndex: start - recent.messages.count, pageSize: 2)
        #expect(!beginning.hasMore)
        #expect((beginning.messages + recent.messages + tail).map(\.id) == ["first", "z0", "a1", "m2", "b3"])

        #expect(bridge.loadMessageTail(sessionId: "chat-a", take: 1).map(\.id) == ["newer"])
        #expect(bridge.loadMessageTail(sessionId: "chat-a", take: 99).map(\.id) ==
                bridge.loadMessages(sessionId: "chat-a").map(\.id))
        #expect(bridge.loadMessageTail(sessionId: "chat-a", take: nil).map(\.id) ==
                bridge.loadMessages(sessionId: "chat-a").map(\.id))
        #expect(bridge.loadMessageTail(sessionId: "chat-a", take: 0).isEmpty)
        #expect(bridge.loadMessageTail(sessionId: "chat-a", take: -1).isEmpty)
        #expect(bridge.loadMessageTail(sessionId: "does-not-exist", take: 2).isEmpty)
    }

    @Test("Newer pages stay contiguous after a same-second append to a middle window")
    func newerPagesStayAdjacentAcrossTimestampTies() throws {
        let (db, bridge) = try fixture()
        let middle = try #require(bridge.loadMessageWindow(
            sessionId: "chat-a", messageID: "a1", before: 1, after: 0
        ))
        #expect(middle.startIndex == 1)
        #expect(middle.endIndex == 3)
        #expect(middle.messages.map(\.id) == ["z0", "a1"])
        #expect(middle.hasOlder && middle.hasNewer)

        // Append in deliberately nonalphabetical order at the existing last
        // timestamp, with a foreign-chat row between the new local rows.
        try db.insertMessage(id: "late-z", sessionId: "chat-a", role: "user", content: "later")
        try db.insertMessage(id: "foreign-late", sessionId: "chat-b", role: "user", content: "other chat")
        try db.insertMessage(id: "late-a", sessionId: "chat-a", role: "user", content: "latest")
        let sql = try #require(db.db)
        try sql.execute("UPDATE messages SET created_at = 120 WHERE id IN ('late-z', 'foreign-late', 'late-a')")

        let start = middle.endIndex
        let first = bridge.loadNewerPage(sessionId: "chat-a", afterIndex: start, pageSize: 2)
        #expect(first.messages.map(\.id) == ["m2", "b3"])
        #expect(first.hasMore)
        let secondStart = start + first.messages.count
        let second = bridge.loadNewerPage(sessionId: "chat-a", afterIndex: secondStart, pageSize: 1)
        #expect(second.messages.map(\.id) == ["late-z"])
        #expect(second.hasMore)
        let lastStart = secondStart + second.messages.count
        let last = bridge.loadNewerPage(sessionId: "chat-a", afterIndex: lastStart, pageSize: 3)
        #expect(last.messages.map(\.id) == ["late-a"])
        #expect(!last.hasMore)

        let older = bridge.loadOlderPage(sessionId: "chat-a", beforeIndex: middle.startIndex, pageSize: 2)
        #expect(older.messages.map(\.id) == ["first"])
        #expect(!older.hasMore)
        let joined = older.messages + middle.messages + first.messages + second.messages + last.messages
        let ids = joined.map(\.id)
        #expect(ids == ["first", "z0", "a1", "m2", "b3", "late-z", "late-a"])
        #expect(Set(ids).count == ids.count)
        #expect(ids == bridge.loadMessages(sessionId: "chat-a").map(\.id))

        let pastEnd = bridge.loadNewerPage(
            sessionId: "chat-a", afterIndex: lastStart + last.messages.count, pageSize: 2
        )
        #expect(pastEnd.messages.isEmpty && !pastEnd.hasMore)
    }

    @Test("Navigator reads actual stored times in its own chat, not assistant rows")
    func recordedNavigatorTimesBelongToOwnUserRows() throws {
        let (db, bridge) = try fixture()
        let sql = try #require(db.db)
        try db.insertMessage(id: "other-chat-user", sessionId: "chat-b", role: "user", content: "other")
        try db.insertMessage(id: "own-assistant", sessionId: "chat-a", role: "assistant", content: "reply")
        try sql.execute("UPDATE messages SET created_at = 80 WHERE id IN ('other-chat-user', 'own-assistant')")

        let a = bridge.loadNavigatorIndex(sessionId: "chat-a")
        #expect(a.map(\.id) == ["first", "z0", "a1", "m2", "b3"])
        #expect(a.map(\.ordinal) == [1, 2, 3, 4, 5])
        #expect(a.map { $0.recordedAt?.timeIntervalSince1970 } == [100, 120, 120, 120, 120])
        #expect(a.first?.recordedAtUTC == "1970-01-01T00:01:40Z")

        let b = bridge.loadNavigatorIndex(sessionId: "chat-b")
        #expect(b.map(\.id) == ["other-chat-user"])
        #expect(b.first?.recordedAt?.timeIntervalSince1970 == 80)
        #expect(bridge.loadNavigatorIndex(sessionId: "does-not-exist").isEmpty)

        // A later read of the same stored content sees the same value.
        #expect(bridge.loadNavigatorIndex(sessionId: "chat-a") == a)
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
