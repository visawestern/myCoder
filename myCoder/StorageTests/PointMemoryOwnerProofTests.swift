import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Defensive point-memory owner proof")
struct PointMemoryOwnerProofTests {
    private let root = "/synthetic-memory-e\u{301}"
    private let aliasRoot = "/synthetic-memory-\u{e9}"
    private let otherRoot = "/synthetic-memory-other"
    private let chat = "chat-e\u{301}"
    private let aliasChat = "chat-\u{e9}"
    private let prior = "row-e\u{301}"
    private let aliasPrior = "row-\u{e9}"
    private let request = "current-user"

    @Test("Exact existing scope and earlier user source are proved before any other operation")
    func deniesForeignOrUnprovenRows() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try seed(db)
        let owner = try scope(chat, root)
        let sameProject = try scope(aliasChat, root)
        let otherProject = try scope("other-chat", otherRoot)
        let wrongProject = try scope(chat, aliasRoot)
        let wrongDirectory = try scope("wrong-directory", root)
        let wrongProjectPath = try scope("moved-chat", "/synthetic-moved")
        #expect(root == aliasRoot && chat == aliasChat && prior == aliasPrior)
        #expect(!root.utf8.elementsEqual(aliasRoot.utf8) && owner != sameProject)
        try sql.execute("PRAGMA query_only = ON")
        let writes = sql.totalChanges
        let trace = Mutex<[String]>([])
        sql.trace { statement in trace.withLock { $0.append(statement) } }
        defer { sql.trace(nil) }

        #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
                                         requestUserID: request) == .requestOwnerMatched)
        #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
            requestUserID: request, earlierSourceUserID: prior) == .requestAndEarlierSourceOwnerMatched)
        // A genuinely earlier stored second wins even with a greater rowid.
        #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
            requestUserID: request, earlierSourceUserID: "older-date-later-row") == .requestAndEarlierSourceOwnerMatched)
        // A genuinely later stored second cannot be admitted even with a smaller rowid.
        for badChronology in ["later-date-earlier-row", "date-text", "date-fractional", "date-blob"] {
            #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
                requestUserID: request, earlierSourceUserID: badChronology) == .denied)
        }
        // Ownership-only says nothing about the current row's chronology.
        #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
            requestUserID: "date-text") == .requestOwnerMatched)
        #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
            requestUserID: "date-text", earlierSourceUserID: prior) == .denied)
        for foreign in [sameProject, otherProject, wrongProject, wrongDirectory, wrongProjectPath] {
            #expect(db.pointMemoryOwnerProof(scope: foreign, expectedGeneration: generation,
                                             requestUserID: request, earlierSourceUserID: prior) == .denied)
        }
        #expect(db.pointMemoryOwnerProof(scope: wrongDirectory, expectedGeneration: generation,
                                         requestUserID: "wrong-dir-user") == .denied)
        #expect(db.pointMemoryOwnerProof(scope: wrongProjectPath, expectedGeneration: generation,
                                         requestUserID: "moved-user") == .denied)
        for invalidSource in [aliasPrior, "foreign-user", "assistant-row", "later-user", request, "missing"] {
            #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
                requestUserID: request, earlierSourceUserID: invalidSource) == .denied)
        }
        #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
                                         requestUserID: "assistant-row") == .denied)

        let beforeInvalid = trace.withLock { $0.count }
        for invalid in ["", " ", " padded ", "x\0y", "line\nbreak", String(repeating: "q", count: 1025)] {
            #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
                                             requestUserID: invalid) == .denied)
            #expect(db.pointMemoryOwnerProof(scope: owner, expectedGeneration: generation,
                requestUserID: request, earlierSourceUserID: invalid) == .denied)
        }
        #expect(trace.withLock { $0.count } == beforeInvalid)
        let statements = trace.withLock { $0 }
        #expect(!statements.isEmpty && statements.allSatisfy {
            let text = $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            return text.hasPrefix("select ") && !text.contains("content") && !text.contains("memory_chunks")
                && !text.contains("metadata") && !text.contains("synthetic private body")
                && !text.contains("message_parts")
        })
        #expect(sql.totalChanges == writes)
    }

    @Test("A disconnected or replaced generation cannot admit old exact IDs after SQLite reopens")
    func staleGenerationIsDenied() throws {
        let scratch = try TestDatabaseScratch.directory("point-memory-owner-proof")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("fixture.sqlite"))
        defer { manager.disconnectForReset() }
        let first = try #require(manager.startupReadReceipt)
        try seed(manager)
        let owner = try scope(chat, root)
        #expect(manager.pointMemoryOwnerProof(scope: owner, expectedGeneration: first,
            requestUserID: request, earlierSourceUserID: prior) == .requestAndEarlierSourceOwnerMatched)
        manager.disconnectForReset()
        #expect(manager.pointMemoryOwnerProof(scope: owner, expectedGeneration: first,
            requestUserID: request, earlierSourceUserID: prior) == .denied)
        manager.reopenAfterReset()
        let next = try #require(manager.startupReadReceipt)
        #expect(next != first)
        let sql = try #require(manager.db)
        try sql.execute("PRAGMA query_only = ON")
        let writes = sql.totalChanges
        let trace = Mutex<[String]>([])
        sql.trace { statement in trace.withLock { $0.append(statement) } }
        defer { sql.trace(nil) }
        #expect(manager.pointMemoryOwnerProof(scope: owner, expectedGeneration: first,
            requestUserID: request) == .denied)
        #expect(manager.pointMemoryOwnerProof(scope: owner, expectedGeneration: first,
            requestUserID: request, earlierSourceUserID: prior) == .denied)
        #expect(trace.withLock { $0.isEmpty })
        #expect(manager.pointMemoryOwnerProof(scope: owner, expectedGeneration: next,
            requestUserID: request, earlierSourceUserID: prior) == .requestAndEarlierSourceOwnerMatched)
        #expect(trace.withLock { $0.count } == 1)
        #expect(sql.totalChanges == writes)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private func scope(_ session: String, _ project: String) throws -> PassiveRecordedFileJournalScope {
        try #require(PassiveRecordedFileJournalScope(sessionID: session, projectRoot: project, workspaceRoot: project))
    }

    private func seed(_ db: DatabaseManager) throws {
        try db.insertProject(id: root, name: "Synthetic A", path: root)
        try db.insertProject(id: otherRoot, name: "Synthetic B", path: otherRoot)
        try db.insertProject(id: "/synthetic-moved", name: "Moved synthetic", path: "/another-path")
        try db.insertSession(id: chat, projectId: root, title: "A", directory: root)
        try db.insertSession(id: aliasChat, projectId: root, title: "B", directory: root)
        try db.insertSession(id: "other-chat", projectId: otherRoot, title: "C", directory: otherRoot)
        try db.insertSession(id: "wrong-directory", projectId: otherRoot, title: "Mismatch", directory: root)
        try db.insertSession(id: "moved-chat", projectId: "/synthetic-moved", title: "Moved", directory: "/synthetic-moved")
        for (id, session, role) in [(prior, chat, "user"), (aliasPrior, aliasChat, "user"),
            ("foreign-user", "other-chat", "user"), ("assistant-row", chat, "assistant"),
            ("later-date-earlier-row", chat, "user"), ("date-text", chat, "user"),
            ("date-fractional", chat, "user"), ("date-blob", chat, "user"),
            (request, chat, "user"), ("later-user", chat, "user"), ("older-date-later-row", chat, "user"),
            ("wrong-dir-user", "wrong-directory", "user"), ("moved-user", "moved-chat", "user")] {
            try db.insertMessage(id: id, sessionId: session, role: role, content: "Synthetic private body")
        }
        // Same-second row ordering uses the already stored rowid, not an
        // invented timestamp or lexical order of equal-looking IDs.
        let sql = try #require(db.db)
        try sql.execute("UPDATE messages SET created_at = 42")
        try sql.execute("UPDATE messages SET created_at = 43 WHERE id = 'later-date-earlier-row'")
        try sql.execute("UPDATE messages SET created_at = 41 WHERE id = 'older-date-later-row'")
        // SQLite INTEGER affinity does not prohibit these non-integer storage classes.
        try sql.execute("UPDATE messages SET created_at = 'invalid' WHERE id = 'date-text'")
        try sql.execute("UPDATE messages SET created_at = 41.5 WHERE id = 'date-fractional'")
        try sql.execute("UPDATE messages SET created_at = X'3431' WHERE id = 'date-blob'")
        #expect(try sql.scalar("SELECT typeof(created_at) FROM messages WHERE id = 'date-text'") as? String == "text")
        #expect(try sql.scalar("SELECT typeof(created_at) FROM messages WHERE id = 'date-fractional'") as? String == "real")
        #expect(try sql.scalar("SELECT typeof(created_at) FROM messages WHERE id = 'date-blob'") as? String == "blob")
    }
}
