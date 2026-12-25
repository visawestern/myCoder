import Foundation
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Bounded current passive resident message-table tail")
struct BoundedLocalDisplayTailTests {
    @Test("Read-only single exact latest sixty rows, ties, foreign data and 61st-key sentinel")
    func ownedTailEqualsOrdinarySpan() throws {
        let db = try fixture()
        let connection = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let baseline = try db.getMessagesBySession(sessionId: "chat")
        try connection.execute("PRAGMA query_only = ON")
        let read = try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation)
        let span = try #require(read)
        let ordinary = try db.readLocalDisplayHistorySpan(sessionID: "chat", userAnchorCount: 30)
        #expect(span == ordinary)
        #expect(span.rows.map(\.position.id) == baseline.suffix(60).map(\.id))
        #expect(span.rows.map(\.content) == baseline.suffix(60).map(\.content))
        #expect(span.rows.first?.position == span.earlierCursor && span.rows.last?.position == span.upper)
        #expect(span.rows.allSatisfy { $0.position.createdAt == 42 && $0.sessionID == "chat" })
        #expect(span.userAnchors.count == 30 && !span.hasNewerRows)
        #expect(try db.readBoundedLocalDisplayTail(sessionID: "foreign", expectedGeneration: generation) == nil)
        #expect(try db.getMessagesBySession(sessionId: "chat").map(\.id) == baseline.map(\.id))
    }

    @Test("No unanchored, unknown, short, oversized or malformed payload can return partial evidence")
    func boundedAndStrict() throws {
        let db = try fixture()
        let connection = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        // A valid 61st older payload may be huge: it is only a key sentinel.
        try connection.execute("UPDATE messages SET content = zeroblob(524289) WHERE id = 'row239'")
        let sentinel = try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation)
        #expect(sentinel?.rows.count == 60)
        try connection.execute("UPDATE messages SET role = 'assistant' WHERE id = 'row240'")
        #expect(try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation) == nil)
        try connection.execute("UPDATE messages SET role = 'user' WHERE id = 'row240'")
        try connection.execute("UPDATE messages SET role = 'unknown' WHERE id = 'row241'")
        #expect(try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation) == nil)
        try connection.execute("UPDATE messages SET role = 'assistant' WHERE id = 'row241'")
        try connection.execute("UPDATE messages SET content = CAST(zeroblob(524289) AS TEXT) WHERE id = 'row241'")
        #expect(try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation) == nil)
        try connection.execute("UPDATE messages SET content = 'restored' WHERE id = 'row241'")
        try connection.execute("UPDATE messages SET prompt_tokens = zeroblob(524289) WHERE id = 'row241'")
        #expect(try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation) == nil)
        try connection.execute("UPDATE messages SET prompt_tokens = NULL WHERE id = 'row241'")
        try connection.execute("UPDATE messages SET content = CAST(X'F09080' AS TEXT) WHERE id = 'row241'")
        #expect(try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation) == nil)
        try connection.execute("UPDATE messages SET content = 'valid' WHERE id = 'row241'")
        let restored = try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: generation)
        #expect(restored?.rows.count == 60)
    }

    @Test("Foreign preparation generation cannot authorize the current read")
    func generationFence() throws {
        let db = try fixture()
        let other = DatabaseManager.createInMemory()
        let foreign = try #require(other.startupReadReceipt)
        #expect(try db.readBoundedLocalDisplayTail(sessionID: "chat", expectedGeneration: foreign) == nil)
    }

    private func fixture() throws -> DatabaseManager {
        let db = DatabaseManager.createInMemory()
        let connection = try #require(db.db)
        try #require(db.isInMemory && db.dbPath == ":memory:")
        try db.insertProject(id: "synthetic", name: "Synthetic", path: "/synthetic-tail")
        for chat in ["chat", "foreign"] {
            try db.insertSession(id: chat, projectId: "synthetic", title: chat, directory: "/synthetic-tail")
        }
        try db.inTransaction {
            for index in 0..<300 {
                try db.insertMessage(id: "row\(index)", sessionId: "chat",
                    role: index.isMultiple(of: 2) ? "user" : "assistant",
                    content: "Synthetic \(index)", reasoning: index.isMultiple(of: 2) ? nil : "reasoning",
                    isFinished: index != 299)
                if index.isMultiple(of: 10) {
                    try db.insertMessage(id: "foreign\(index)", sessionId: "foreign",
                        role: "user", content: "foreign")
                }
            }
        }
        try connection.execute("UPDATE messages SET created_at = 42")
        return db
    }
}
