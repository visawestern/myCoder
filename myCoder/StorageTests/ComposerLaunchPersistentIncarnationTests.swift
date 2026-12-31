import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("Permanent saved Composer session identity")
struct ComposerLaunchPersistentIncarnationTests {
    private enum Scenario: CaseIterable, Sendable { case identicalRecreation, directoryRoundTrip }

    @Test("Same rowid and creation never re-admit stale Composer human append or delayed draft clear",
          arguments: Scenario.allCases)
    private func staleSavedSessionDeniesBothWrites(scenario: Scenario) throws {
        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db)
        let root = ChatSession.standaloneProjectKey
        let id = "synthetic-saved-composer"
        let draft = "Original exact draft"
        let attachments = "[]"
        try db.insertSession(id: id, projectId: root, title: "Original", directory: "")
        let sql = try #require(db.db)
        try #require(try db.setSessionDraft(sessionId: id, text: draft, attachmentsJSON: attachments))
        try sql.run("UPDATE sessions SET created_at=101 WHERE id=?", id)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: id, expectedDirectory: "",
            expectedGeneration: generation)
        let original = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
            expectedGeneration: generation)
        let rowid = try #require(try sql.scalar("SELECT rowid FROM sessions WHERE id=?", id) as? Int64)
        try sql.transaction(.immediate) {
            switch scenario {
            case .identicalRecreation:
                try sql.run("DELETE FROM sessions WHERE id=?", id)
                try sql.run("""
                    INSERT INTO sessions(rowid,id,project_id,title,created_at,updated_at,directory,draft_text,draft_attachments)
                    VALUES(?,?,?,'Original',101,101,'',?,?)
                    """, rowid, id, root, draft, attachments)
            case .directoryRoundTrip:
                try sql.run("UPDATE sessions SET directory='/synthetic/other-owner' WHERE id=?", id)
                try sql.run("UPDATE sessions SET directory='' WHERE id=?", id)
            }
        }
        #expect(try sql.scalar("SELECT rowid FROM sessions WHERE id=?", id) as? Int64 == rowid)
        #expect(try sql.scalar("SELECT created_at FROM sessions WHERE id=?", id) as? Int64 == 101)
        let currentScope = try db.readOrdinaryHistoryScope(sessionID: id, expectedDirectory: "",
            expectedGeneration: generation)
        #expect(currentScope.owner == scope.owner && currentScope.storage == scope.storage)
        #expect(try !db.isComposerLaunchStorageCurrent(original))
        let expected = [ComposerLaunchDraftFields(text: draft, attachmentsJSON: attachments)]
        let clear = ComposerLaunchDraftFields(text: nil, attachmentsJSON: nil)
        let message = Message(id: "new-human", role: .user, content: "Synthetic human", parts: [.text("Synthetic human")])
        #expect(throws: QueuedHumanAppendError.staleOwner) {
            _ = try bridge.commitNewQueuedHuman(message, scope: currentScope, composerOwner: original)
        }
        #expect(try !db.replaceCommittedComposerDraft(sessionID: id, owner: original,
            expected: expected, replacement: clear))
        #expect(try sql.scalar("SELECT count(*) FROM messages WHERE id='new-human'") as? Int64 == 0)
        #expect(try sql.scalar("SELECT draft_text FROM sessions WHERE id=?", id) as? String == draft)
        #expect(try sql.scalar("SELECT draft_attachments FROM sessions WHERE id=?", id) as? String == attachments)
        let replacement = try db.captureComposerLaunchStorage(scope: currentScope, workspaceRoot: nil,
            expectedGeneration: generation)
        #expect(replacement != original)
        #expect(try db.isComposerLaunchStorageCurrent(replacement))
        let committed = try bridge.commitNewQueuedHuman(message, scope: currentScope, composerOwner: replacement)
        #expect(committed.messageID == message.id)
        #expect(try db.replaceCommittedComposerDraft(sessionID: id, owner: replacement,
            expected: expected, replacement: clear))
        #expect(try sql.scalar("SELECT draft_text FROM sessions WHERE id=?", id) == nil)
        #expect(try sql.scalar("SELECT count(*) FROM messages WHERE id='new-human'") as? Int64 == 1)
    }
}
