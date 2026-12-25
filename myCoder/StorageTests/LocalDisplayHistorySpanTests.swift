import Foundation
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Atomic passive display message-table spans")
struct LocalDisplayHistorySpanTests {
    @Test("Ten anchors retain all 80 response rows, exact payload and prefix on the previous page")
    func longTurnAndReadOnlyPaging() throws {
        let (database, groups) = try fixture()
        let sql = try #require(database.db)
        let canonical = try database.getMessagesBySession(sessionId: "chat-a")
        try sql.execute("PRAGMA query_only = ON")

        let latest = try #require(try database.readLocalDisplayHistorySpan(sessionID: "chat-a", userAnchorCount: 10))
        let expected = Array(groups.suffix(10).joined())
        #expect(latest.rows.count == 106 && latest.rows.map(\.position.id) == expected)
        #expect(latest.userAnchors.map(\.id) == groups.suffix(10).compactMap(\.first))
        #expect(latest.rows.allSatisfy { $0.sessionID == "chat-a" && $0.position.createdAt == 42 })
        #expect(latest.rows.map(\.position.rowID) == latest.rows.map(\.position.rowID).sorted())
        #expect(latest.upper?.id == expected.last && !latest.upperIsExclusive)
        #expect(latest.hasEarlierRows && !latest.hasNewerRows)
        #expect(latest.rows.last?.persistedIsFinished == false)
        #expect(latest.rows.last?.reasoning == "unfinished reasoning")
        #expect(latest.rows.last?.metadata == "{\"sample\":\"pending\"}")
        #expect(latest.rows.last?.modelID == "fixture-model")
        #expect(latest.rows.last?.providerID == "fixture-provider")
        #expect(latest.rows.last?.record.content == "reply 79")

        try verifyMixedOutcomes(in: latest, groups: groups)

        let cursor = try #require(latest.earlierCursor)
        let older = try #require(try database.readLocalDisplayHistorySpan(
            sessionID: "chat-a", before: cursor, userAnchorCount: 10))
        #expect(older.rows.map(\.position.id) == ["unanchored-prefix"] + Array(groups.prefix(3).joined()))
        #expect(!older.hasEarlierRows && older.hasNewerRows)
        #expect(older.upper == cursor && older.upperIsExclusive)
        #expect(older.rows.map(\.position.id).filter { expected.contains($0) }.isEmpty)
        let reconstructed = older.rows + latest.rows
        #expect(reconstructed.map(\.position.id) == canonical.map(\.id))
        #expect(reconstructed.map(\.content) == canonical.map(\.content))
        #expect(reconstructed.map(\.metadata) == canonical.map(\.metadata))
        #expect(reconstructed.map(\.persistedIsFinished) == canonical.map(\.isFinished))
        #expect(reconstructed.map(\.reasoning) == canonical.map(\.reasoning))
        #expect(try database.getMessagesBySession(sessionId: "chat-a").map(\.id) == canonical.map(\.id))
    }

    @Test("The bounded opening witness and metadata locate but do not load the complete latest-ten span")
    func openingWitnessDoesNotReadUnselectedPayload() throws {
        let (database, groups) = try fixture()
        let sql = try #require(database.db)
        // Only the selected message-table interval may reach the decoder.
        // Keep an invalid flag in an older answer while the latest ten and
        // their cursor still remain valid. The same row must fail decoding
        // when explicitly selected through the older cursor.
        try sql.run("UPDATE messages SET is_finished = ? WHERE id = ?", Int64(2), "user-100-reply-0")
        try sql.execute("PRAGMA query_only = ON")

        let boundaries = try #require(try database.readLocalDisplayTurnBoundaries(sessionID: "chat-a", count: 10))
        let opening = try database.readPassiveOpeningTailRecords(sessionID: "chat-a", take: 60)
        let witness = try #require(opening.witness)
        let latest = try #require(try database.readLocalDisplayHistorySpan(sessionID: "chat-a", userAnchorCount: 10))
        let before = try #require(latest.earlierCursor)
        let finalRequest = try #require(groups.last?.first)
        #expect(latest.rows.map(\.position.id) == Array(groups.suffix(10).joined()))
        #expect(boundaries.userAnchors == latest.userAnchors && boundaries.upper == latest.upper)
        #expect(boundaries.userAnchors.first == before && boundaries.precedingUser?.id == groups[2].first)
        #expect(witness.sessionID == "chat-a" && witness.limit == 60)
        #expect(witness.positions == latest.rows.suffix(60).map(\.position))
        #expect(opening.records.map(\.id) == witness.positions.map(\.id))
        #expect(opening.records.first?.role == "assistant" && !witness.positions.contains { $0.id == finalRequest })
        do {
            _ = try database.readLocalDisplayHistorySpan(sessionID: "chat-a", before: before, userAnchorCount: 10)
            Issue.record("Explicit older page accepted an invalid persisted flag")
        } catch DatabaseError.invalidData {
            // The invalid older payload is detected only when selected.
        }
    }

    @Test("Continuation key is exact and owned, and same-second tail append cannot shift an older page")
    func stableContinuationAndForeignRejection() throws {
        let (database, _) = try fixture()
        let sql = try #require(database.db)
        let latest = try #require(try database.readLocalDisplayHistorySpan(sessionID: "chat-a", userAnchorCount: 3))
        let cursor = try #require(latest.earlierCursor)
        let older = try #require(try database.readLocalDisplayHistorySpan(
            sessionID: "chat-a", before: cursor, userAnchorCount: 3))
        try database.insertMessage(id: "new-z", sessionId: "chat-a", role: "user", content: "new")
        try database.insertMessage(id: "foreign-z", sessionId: "chat-b", role: "user", content: "foreign")
        try database.insertMessage(id: "new-a", sessionId: "chat-a", role: "assistant", content: "reply")
        try sql.execute("UPDATE messages SET created_at = 42 WHERE id IN ('new-z','foreign-z','new-a')")
        #expect(try database.readLocalDisplayHistorySpan(
            sessionID: "chat-a", before: cursor, userAnchorCount: 3) == older)
        let updated = try #require(try database.readLocalDisplayHistorySpan(sessionID: "chat-a", userAnchorCount: 3))
        #expect(updated.upper?.id == "new-a")
        #expect(updated.userAnchors.last?.id == "new-z")

        let wrongTime = LocalDisplayHistoryPosition(id: cursor.id, createdAt: cursor.createdAt + 1, rowID: cursor.rowID)
        let wrongRowID = LocalDisplayHistoryPosition(id: cursor.id, createdAt: cursor.createdAt, rowID: cursor.rowID + 1)
        let missing = LocalDisplayHistoryPosition(id: "absent", createdAt: cursor.createdAt, rowID: cursor.rowID)
        let assistant = try #require(latest.rows.first(where: { $0.role == "assistant" })?.position)
        let foreignPage = try #require(try database.readLocalDisplayHistorySpan(sessionID: "chat-b", userAnchorCount: 3))
        let foreign = try #require(foreignPage.userAnchors.last)
        for invalid in [wrongTime, wrongRowID, missing, assistant, foreign] {
            #expect(try database.readLocalDisplayHistorySpan(
                sessionID: "chat-a", before: invalid, userAnchorCount: 3) == nil)
        }
        // A historical deletion/change invalidates the old key, not a shifted offset.
        try sql.run("UPDATE messages SET created_at = ? WHERE id = ?", Int64(43), cursor.id)
        #expect(try database.readLocalDisplayHistorySpan(
            sessionID: "chat-a", before: cursor, userAnchorCount: 3) == nil)
    }

    @Test("Valid empty range, no-user prefix, and invalid count stay distinct")
    func emptyAndPrefixRanges() throws {
        let (database, _) = try fixture()
        try database.insertSession(id: "empty-before", projectId: "synthetic", title: "Empty before", directory: "")
        try database.insertMessage(id: "only-user", sessionId: "empty-before", role: "user", content: "user")
        let only = try #require(try database.readLocalDisplayHistorySpan(
            sessionID: "empty-before", userAnchorCount: 1))
        let first = try #require(only.userAnchors.first)
        let beforeFirst = try #require(try database.readLocalDisplayHistorySpan(
            sessionID: "empty-before", before: first, userAnchorCount: 1))
        #expect(beforeFirst.rows.isEmpty && beforeFirst.upper == first)
        #expect(beforeFirst.upperIsExclusive && !beforeFirst.hasEarlierRows)
        let empty = try #require(try database.readLocalDisplayHistorySpan(sessionID: "empty", userAnchorCount: 10))
        #expect(empty.rows.isEmpty && empty.upper == nil)
        #expect(!empty.hasEarlierRows && !empty.hasNewerRows)
        let prefix = try #require(try database.readLocalDisplayHistorySpan(sessionID: "no-user", userAnchorCount: 10))
        #expect(prefix.rows.map(\.position.id) == ["orphan"])
        #expect(prefix.userAnchors.isEmpty && prefix.upper?.id == "orphan")
        #expect(!prefix.hasEarlierRows)
        for invalid in [0, -1, Int.max] {
            #expect(try database.readLocalDisplayHistorySpan(sessionID: "chat-a", userAnchorCount: invalid) == nil)
        }
    }

    private func verifyMixedOutcomes(in span: LocalDisplayHistorySpan, groups: [[String]]) throws {
        // Persisted state does not decide whether a user anchor is counted.
        // A failed response can be marked finished, and a stopped response's
        // metadata still belongs to its request, not to the next request.
        let failedID = try #require(groups[8].last)
        let failed = try #require(span.rows.first { $0.position.id == failedID })
        #expect(failed.content == "Synthetic provider failure" && failed.persistedIsFinished)
        let stoppedID = try #require(groups[9].last)
        let stopped = try #require(span.rows.first { $0.position.id == stoppedID })
        #expect(stopped.persistedIsFinished && MessageMetadataCodec.decode(stopped.metadata).wasInterrupted)
        let unanswered = try #require(groups[10].first)
        let following = try #require(groups[11].first)
        let userIDs = span.userAnchors.map(\.id)
        let rowIDs = span.rows.map(\.position.id)
        #expect(groups[10].count == 1 && userIDs.contains(unanswered))
        #expect(rowIDs.drop(while: { $0 != unanswered }).prefix(2).elementsEqual([unanswered, following]))
    }

    private func fixture() throws -> (DatabaseManager, [[String]]) {
        let database = DatabaseManager.createInMemory()
        let sql = try #require(database.db)
        try #require(database.isInMemory && database.dbPath == ":memory:")
        try database.insertProject(id: "synthetic", name: "Synthetic", path: "/synthetic-display-span")
        for chat in ["chat-a", "chat-b", "no-user", "empty"] {
            try database.insertSession(id: chat, projectId: "synthetic", title: chat, directory: "")
        }
        try database.insertMessage(id: "unanchored-prefix", sessionId: "chat-a", role: "assistant", content: "prefix")
        try database.insertMessage(id: "orphan", sessionId: "no-user", role: "assistant", content: "orphan")
        var groups: [[String]] = []
        for index in 0..<13 {
            let anchor = "user-\(100 - index)"
            try database.insertMessage(id: anchor, sessionId: "chat-a", role: "user",
                                       content: index == 11 ? "" : "question \(index)")
            if index == 11 {
                try database.insertMessagePart(id: "fixture-image", messageId: anchor, type: "image",
                                               content: "image/png|fixture", sequenceOrder: 0)
            }
            try database.insertMessage(id: "foreign-\(index)", sessionId: "chat-b", role: "user", content: "other")
            var group = [anchor]
            let replyCount = index == 12 ? 80 : (index == 10 ? 0 : 2)
            for answer in 0..<replyCount {
                let id = "\(anchor)-reply-\(answer)"
                let pending = index == 12 && answer == 79
                let failed = index == 8 && answer == 1
                let stopped = index == 9 && answer == 1
                let metadata: String? = stopped ? try MessageMetadataCodec.encodeInterruptedRecovery(nil) : nil
                let content = failed ? "Synthetic provider failure" : "reply \(answer)"
                try database.insertMessage(id: id, sessionId: "chat-a", role: "assistant", content: content,
                                           modelId: pending ? "fixture-model" : nil,
                                           providerId: pending ? "fixture-provider" : nil,
                                           reasoning: pending ? "unfinished reasoning" : nil,
                                           metadata: pending ? "{\"sample\":\"pending\"}" : metadata, isFinished: !pending)
                group.append(id)
            }
            groups.append(group)
        }
        try sql.execute("UPDATE messages SET created_at = 42")
        return (database, groups)
    }
}
