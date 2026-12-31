import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("G-A6 unattended guidance atomic owned writes")
struct HeadlessTaskGuidanceAtomicWritesTests {
    private func fixture() throws -> (DatabaseBridge, HeadlessTaskGuidanceStoredSession) {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db)
        bridge.createSession(id: "A", projectId: ChatSession.standaloneProjectKey, title: "A", directory: "")
        bridge.createSession(id: "B", projectId: ChatSession.standaloneProjectKey, title: "B", directory: "")
        let generation = try #require(db.startupReadReceipt)
        let session = try db.readHeadlessTaskGuidanceSession(sessionID: "A", expectedGeneration: generation)
        return (bridge, session)
    }

    @Test("Owned initial and exact terminal writes commit one real human/assistant, one text part and real usage")
    func currentOwnerCommits() throws {
        let (bridge, session) = try fixture()
        let authored = try bridge.saveHeadlessTaskGuidanceUser(session: session, userID: "human", text: "Brainstorm")
        let usage = UsageCapture(promptTokens: 7, completionTokens: 11, costUSD: 0.01, modelID: "m", providerID: "p")
        try bridge.saveHeadlessTaskGuidanceReply(session: session, authored: authored, assistantID: "answer",
            text: "Ideas", usage: usage)
        let rows = try bridge.db.getMessagesBySession(sessionId: "A")
        #expect(rows.map(\.id) == ["human", "answer"])
        #expect(rows.map(\.content) == ["Brainstorm", "Ideas"])
        #expect(authored.parts.count == 1 && authored.record.id == "human")
        let connection = try #require(bridge.db.db)
        #expect(try connection.scalar("SELECT tokens_used FROM sessions WHERE id='A'") as? Int64 == 18)
        #expect(try connection.scalar("SELECT count(*) FROM message_parts WHERE message_id='human'") as? Int64 == 1)
        #expect(try bridge.db.getMessagesBySession(sessionId: "B").isEmpty)
    }

    @Test("Session incarnation replacement refuses initial write and leaves no orphan part")
    func staleSessionRefusesFirstWrite() throws {
        let (bridge, session) = try fixture()
        let connection = try #require(bridge.db.db)
        try connection.run("UPDATE sessions SET created_at=created_at+1 WHERE id='A'")
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try bridge.saveHeadlessTaskGuidanceUser(session: session, userID: "human", text: "Brainstorm")
        }
        #expect(try connection.scalar("SELECT count(*) FROM messages WHERE id='human'") as? Int64 == 0)
        #expect(try connection.scalar("SELECT count(*) FROM message_parts WHERE message_id='human'") as? Int64 == 0)
    }

    @Test("Identical recreated physical session before initial append cannot inherit the retained write epoch")
    func sameRowAndSecondABARefusesFirstWrite() throws {
        let (bridge, _) = try fixture()
        let generation = try #require(bridge.db.startupReadReceipt)
        let session = try bridge.db.readHeadlessTaskGuidanceSession(sessionID: "B", expectedGeneration: generation)
        let connection = try #require(bridge.db.db)
        try connection.transaction(.immediate) {
            try connection.run("DELETE FROM sessions WHERE id='B'")
            try connection.run("""
                INSERT INTO sessions(rowid,id,project_id,title,created_at,updated_at,directory)
                VALUES(?,'B',?,'B',?,?,'')
                """, session.rowID, ChatSession.standaloneProjectKey, session.createdAtSeconds, session.createdAtSeconds)
        }
        let replacement = try bridge.db.readHeadlessTaskGuidanceSession(sessionID: "B", expectedGeneration: generation)
        #expect(replacement.rowID == session.rowID && replacement.createdAtSeconds == session.createdAtSeconds)
        #expect(replacement.owner == session.owner && replacement.storage == session.storage)
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try bridge.saveHeadlessTaskGuidanceUser(session: session, userID: "human", text: "Brainstorm")
        }
        #expect(try connection.scalar("SELECT count(*) FROM messages WHERE id='human'") as? Int64 == 0)
    }

    @Test("Later human or same-byte replaced display part denies the actual terminal write atomically", arguments: [false, true])
    func staleHumanRefusesReply(replacePart: Bool) throws {
        let (bridge, session) = try fixture()
        let authored = try bridge.saveHeadlessTaskGuidanceUser(session: session, userID: "human", text: "Brainstorm")
        let connection = try #require(bridge.db.db)
        if replacePart {
            try connection.run("UPDATE message_parts SET id='replacement' WHERE message_id='human'")
        } else {
            try bridge.db.insertMessage(id: "later-user", sessionId: "A", role: "user", content: "Changed topic")
        }
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            try bridge.saveHeadlessTaskGuidanceReply(session: session, authored: authored, assistantID: "answer",
                text: "Stale", usage: nil)
        }
        #expect(try connection.scalar("SELECT count(*) FROM messages WHERE id='answer'") as? Int64 == 0)
        #expect(try connection.scalar("SELECT count(*) FROM message_parts WHERE message_id='answer'") as? Int64 == 0)
    }

    @Test("An unchanged human cannot revive a headless terminal after the physical session owner round trip")
    func exactSessionOwnerABARefusesReply() throws {
        let (bridge, session) = try fixture()
        let authored = try bridge.saveHeadlessTaskGuidanceUser(session: session, userID: "human", text: "Brainstorm")
        let sql = try #require(bridge.db.db)
        try sql.transaction(.immediate) {
            try sql.run("UPDATE sessions SET directory='/synthetic/other-owner' WHERE id='A'")
            try sql.run("UPDATE sessions SET directory='' WHERE id='A'")
        }
        let generation = try #require(bridge.db.startupReadReceipt)
        let replacement = try bridge.db.readHeadlessTaskGuidanceSession(sessionID: "A", expectedGeneration: generation)
        #expect(replacement.owner == session.owner && replacement.storage == session.storage)
        #expect(replacement.rowID == session.rowID && replacement.createdAtSeconds == session.createdAtSeconds)
        #expect(try sql.scalar("SELECT rowid FROM messages WHERE id='human'") as? Int64 == authored.rowID)
        #expect(try sql.scalar("SELECT count(*) FROM message_parts WHERE message_id='human'") as? Int64 == 1)
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try bridge.db.readHeadlessTaskGuidanceHuman(session: session,
                userID: authored.record.id, originalText: authored.record.content)
        }
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            try bridge.saveHeadlessTaskGuidanceReply(session: session, authored: authored, assistantID: "answer",
                text: "Stale answer", usage: nil)
        }
        #expect(try bridge.db.getMessagesBySession(sessionId: "A").map(\.id) == ["human"])
        #expect(try sql.scalar("SELECT count(*) FROM messages WHERE id='answer'") as? Int64 == 0)
    }

    @Test("Existing foreign assistant identifier is not upserted by the guided terminal writer")
    func existingForeignRowUnaffected() throws {
        let (bridge, session) = try fixture()
        let authored = try bridge.saveHeadlessTaskGuidanceUser(session: session, userID: "human", text: "Brainstorm")
        try bridge.db.insertMessage(id: "answer", sessionId: "B", role: "assistant", content: "Foreign")
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            try bridge.saveHeadlessTaskGuidanceReply(session: session, authored: authored, assistantID: "answer",
                text: "Stale", usage: nil)
        }
        #expect(try bridge.db.getMessagesBySession(sessionId: "A").map(\.content) == ["Brainstorm"])
        #expect(try bridge.db.getMessagesBySession(sessionId: "B").map(\.content) == ["Foreign"])
    }
}
