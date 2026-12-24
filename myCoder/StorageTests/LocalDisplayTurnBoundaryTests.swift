import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Local transcript turn boundary metadata")
struct LocalDisplayTurnBoundaryTests {
    @Test("Ten latest user anchors preserve long turns, same-second order, and empty user rows")
    func latestAndOlderAnchors() throws {
        let (db, groups) = try fixture()
        let anchors = groups.compactMap(\.first)
        let latestValue = try db.readLocalDisplayTurnBoundaries(sessionID: "chat-a", count: 10)
        let latest = try #require(latestValue)
        #expect(latest.userAnchors.map(\.id) == Array(anchors.suffix(10)))
        #expect(latest.precedingUser?.id == anchors[2])
        #expect(latest.upper?.id == groups.last?.last)
        #expect(!latest.upperIsExclusive)
        #expect(latest.userAnchors.allSatisfy { $0.createdAt == 42 })
        let rowIDs = latest.userAnchors.map(\.rowID)
        #expect(rowIDs == rowIDs.sorted() && Set(rowIDs).count == 10)

        // This is a boundary oracle, not a displayed/operational turn
        // implementation. A raw 60-row tail cuts the last turn in half.
        #expect(try db.getMessageTail(sessionId: "chat-a", take: 60).allSatisfy { $0.role == "assistant" })
        let all = try db.getMessagesBySession(sessionId: "chat-a").map(\.id)
        let oldest = try #require(latest.userAnchors.first)
        let upper = try #require(latest.upper)
        let from = try #require(all.firstIndex(of: oldest.id))
        let to = try #require(all.firstIndex(of: upper.id))
        #expect(Array(all[from...to]) == groups.suffix(10).flatMap { $0 })
        // One included user has empty content and an image-only part.
        #expect(latest.userAnchors.contains { $0.id == anchors[11] })

        let priorValue = try db.readLocalDisplayTurnBoundaries(
            sessionID: "chat-a", beforeUserID: oldest.id, count: 10
        )
        let prior = try #require(priorValue)
        #expect(prior.userAnchors.map(\.id) == Array(anchors.prefix(3)))
        #expect(prior.precedingUser == nil)
        #expect(prior.upper == oldest && prior.upperIsExclusive)

        let fullOlderPageValue = try db.readLocalDisplayTurnBoundaries(
            sessionID: "chat-a", beforeUserID: anchors[12], count: 10
        )
        let fullOlderPage = try #require(fullOlderPageValue)
        #expect(fullOlderPage.userAnchors.map(\.id) == Array(anchors[2...11]))
        #expect(fullOlderPage.precedingUser?.id == anchors[1])
        #expect(fullOlderPage.upper?.id == anchors[12] && fullOlderPage.upperIsExclusive)

        // A later same-second append (and an interleaved foreign row)
        // cannot shift the prior receipt's upper boundary or anchor IDs.
        let sql = try #require(db.db)
        try db.insertMessage(id: "new-z", sessionId: "chat-a", role: "user", content: "new")
        try db.insertMessage(id: "new-foreign", sessionId: "chat-b", role: "user", content: "other")
        try db.insertMessage(id: "new-a", sessionId: "chat-a", role: "assistant", content: "new reply")
        try sql.execute("UPDATE messages SET created_at = 42 WHERE id IN ('new-z', 'new-foreign', 'new-a')")
        #expect(try db.readLocalDisplayTurnBoundaries(
            sessionID: "chat-a", beforeUserID: oldest.id, count: 10
        ) == prior)
        let nextLatestValue = try db.readLocalDisplayTurnBoundaries(sessionID: "chat-a", count: 10)
        let nextLatest = try #require(nextLatestValue)
        #expect(nextLatest.userAnchors.map(\.id) == Array((anchors + ["new-z"]).suffix(10)))
        #expect(nextLatest.upper?.id == "new-a")
        #expect(latest.upper?.id == groups.last?.last)
    }

    @Test("Invalid cursor is not an empty page; an unanchored prefix is not a user turn")
    func cursorAndPrefixDistinctions() throws {
        let (db, groups) = try fixture()
        let first = try #require(groups.first?.first)
        let reply = try #require(groups.first?.last)
        for foreignOrInvalid in ["foreign-0", reply, "absent"] {
            #expect(try db.readLocalDisplayTurnBoundaries(
                sessionID: "chat-a", beforeUserID: foreignOrInvalid, count: 10
            ) == nil)
        }
        #expect(try db.readLocalDisplayTurnBoundaries(sessionID: "chat-a", count: 0) == nil)
        #expect(try db.readLocalDisplayTurnBoundaries(sessionID: "chat-a", count: Int.max) == nil)

        let beforeFirstValue = try db.readLocalDisplayTurnBoundaries(
            sessionID: "chat-a", beforeUserID: first, count: 10
        )
        let beforeFirst = try #require(beforeFirstValue)
        #expect(beforeFirst.userAnchors.isEmpty && beforeFirst.precedingUser == nil)
        #expect(beforeFirst.upper?.id == first && beforeFirst.upperIsExclusive)
        let raw = try db.getMessagesBySession(sessionId: "chat-a")
        #expect(raw.first?.id == "unanchored-prefix")

        let unanchoredValue = try db.readLocalDisplayTurnBoundaries(sessionID: "no-user", count: 10)
        let unanchored = try #require(unanchoredValue)
        #expect(unanchored.userAnchors.isEmpty && unanchored.precedingUser == nil)
        #expect(unanchored.upper?.id == "orphan" && !unanchored.upperIsExclusive)
        let emptyValue = try db.readLocalDisplayTurnBoundaries(sessionID: "empty", count: 10)
        let empty = try #require(emptyValue)
        #expect(empty.userAnchors.isEmpty && empty.precedingUser == nil && empty.upper == nil)
        #expect(!empty.upperIsExclusive)
    }

    @Test("A different timestamp orders the anchor before rowid tie-breaking")
    func primaryTimestampControlsOrder() throws {
        let (db, groups) = try fixture()
        let ids = groups.compactMap(\.first)
        let sql = try #require(db.db)
        try sql.execute("UPDATE messages SET created_at = 100 WHERE id IN ('user-100', 'user-100-reply-0', 'user-100-reply-1')")
        let receiptValue = try db.readLocalDisplayTurnBoundaries(sessionID: "chat-a", count: 10)
        let receipt = try #require(receiptValue)
        let reordered = Array(ids.dropFirst()) + [ids[0]]
        #expect(receipt.userAnchors.map(\.id) == Array(reordered.suffix(10)))
        #expect(receipt.precedingUser?.id == reordered[2])
        #expect(receipt.upper?.id == groups[0].last)
        #expect(receipt.userAnchors.last?.createdAt == 100)
        #expect(receipt.userAnchors.dropLast().allSatisfy { $0.createdAt == 42 })
    }

    private func fixture() throws -> (DatabaseManager, [[String]]) {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        #expect(db.isInMemory && db.dbPath == ":memory:")
        try db.insertProject(id: "fixture", name: "Fixture", path: "/synthetic-turn-boundaries")
        for chat in ["chat-a", "chat-b", "no-user", "empty"] {
            try db.insertSession(id: chat, projectId: "fixture", title: chat, directory: "/synthetic-turn-boundaries")
        }
        try db.insertMessage(id: "unanchored-prefix", sessionId: "chat-a", role: "assistant", content: "prefix")
        try db.insertMessage(id: "orphan", sessionId: "no-user", role: "assistant", content: "prefix")
        var groups: [[String]] = []
        for index in 0..<13 {
            // Reverse lexical user IDs deliberately differ from insertion order.
            let user = "user-\(100 - index)"
            try db.insertMessage(id: user, sessionId: "chat-a", role: "user",
                                 content: index == 11 ? "" : "question")
            if index == 11 {
                try db.insertMessagePart(id: "synthetic-image", messageId: user, type: "image",
                                         content: "image/png|fixture", sequenceOrder: 0)
            }
            try db.insertMessage(id: "foreign-\(index)", sessionId: "chat-b", role: "user", content: "other")
            var group = [user]
            for answer in 0..<(index == 12 ? 80 : 2) {
                let id = "\(user)-reply-\(answer)"
                try db.insertMessage(id: id, sessionId: "chat-a", role: "assistant", content: "reply")
                group.append(id)
            }
            groups.append(group)
        }
        try sql.execute("UPDATE messages SET created_at = 42")
        return (db, groups)
    }
}
