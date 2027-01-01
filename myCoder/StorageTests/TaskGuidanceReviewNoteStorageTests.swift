import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("G-A6 atomic completed review-note publication")
struct TaskGuidanceReviewNoteStorageTests {
    private func fixture() throws -> (DatabaseBridge, OrdinaryStoredHistoryScope) {
        let database = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: database)
        for id in ["A", "B"] {
            bridge.createSession(id: id, projectId: ChatSession.standaloneProjectKey, title: id, directory: "")
        }
        let generation = try #require(database.startupReadReceipt)
        let scope = try database.readOrdinaryHistoryScope(sessionID: "A", expectedDirectory: "", expectedGeneration: generation)
        try database.insertMessage(id: "human", sessionId: "A", role: "user", content: "Brainstorm", isFinished: false)
        try database.insertMessage(id: "assistant", sessionId: "A", role: "assistant", content: "Options")
        return (bridge, scope)
    }

    @Test("Actual committed system row is exact and feed receipt is current without new human")
    func exactCommit() throws {
        let (bridge, scope) = try fixture()
        let stamp = try bridge.db.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
        let again = try bridge.db.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
        #expect(stamp == again)
        let note = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "human", humanText: "Brainstorm",
            assistantID: "assistant", answer: "Options", noteID: "verdict", note: "Review")
        #expect(note.storedCountBeforeAppend == 2)
        #expect(try bridge.db.isCommittedTaskGuidanceReviewNoteCurrent(note, body: "Review"))
        #expect(try bridge.db.getMessagesBySession(sessionId: "A").map { $0.role } == ["user", "assistant", "system"])
        #expect(try bridge.db.getMessagesBySession(sessionId: "A").map { $0.content } == ["Brainstorm", "Options", "Review"])
        #expect(try bridge.db.getMessagesBySession(sessionId: "B").isEmpty)
        try bridge.db.insertMessage(id: "later", sessionId: "A", role: "user", content: "Another turn")
        #expect(try !bridge.db.isCommittedTaskGuidanceReviewNoteCurrent(note, body: "Review"))
    }

    @Test("Same-body restoration or new human cannot inherit old review", arguments: [false, true])
    func rejectsChangedEpoch(laterHuman: Bool) throws {
        let (bridge, scope) = try fixture()
        let stamp = try bridge.db.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
        if laterHuman {
            try bridge.db.insertMessage(id: "later", sessionId: "A", role: "user", content: "Other")
        } else {
            try bridge.db.insertMessage(id: "assistant", sessionId: "A", role: "assistant", content: "Changed")
            try bridge.db.insertMessage(id: "assistant", sessionId: "A", role: "assistant", content: "Options")
        }
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "human", humanText: "Brainstorm",
                assistantID: "assistant", answer: "Options", noteID: "verdict", note: "Stale")
        }
        #expect(try bridge.db.getMessagesBySession(sessionId: "A").allSatisfy { $0.id != "verdict" })
    }

    @Test("A second SQLite handle's committed change and restoration retires the old publication epoch")
    func otherConnectionABA() throws {
        let home = TestDatabaseScratch.runnerRoot.appendingPathComponent("review-note-epoch-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent("fixture.sqlite")
        let database = DatabaseManager(preparingAt: file)
        let bridge = DatabaseBridge(db: database)
        bridge.createSession(id: "A", projectId: ChatSession.standaloneProjectKey, title: "A", directory: "")
        let generation = try #require(database.startupReadReceipt)
        let scope = try database.readOrdinaryHistoryScope(sessionID: "A", expectedDirectory: "", expectedGeneration: generation)
        try database.insertMessage(id: "human", sessionId: "A", role: "user", content: "Brainstorm")
        try database.insertMessage(id: "assistant", sessionId: "A", role: "assistant", content: "Options")
        let stamp = try database.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
        let second = try Connection(file.path)
        try second.run("UPDATE messages SET content='Changed' WHERE id='assistant'")
        try second.run("UPDATE messages SET content='Options' WHERE id='assistant'")
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "human", humanText: "Brainstorm",
                assistantID: "assistant", answer: "Options", noteID: "verdict", note: "Stale")
        }
        #expect(try database.getMessagesBySession(sessionId: "A").map(\.content) == ["Brainstorm", "Options"])
    }

    @Test("Archived or delegated session cannot authorize a typed reviewer, note commit or feed")
    func retiredOwnerRefusal() throws {
        for change in ["is_archived=1", "parent_session_id='B'", "subagent_status='running'"] {
            let (bridge, scope) = try fixture()
            let stamp = try bridge.db.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
            let sql = try #require(bridge.db.db)
            try sql.run("UPDATE sessions SET " + change + " WHERE id='A'")
            #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
                try bridge.db.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
            }
            #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
                _ = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "human", humanText: "Brainstorm",
                    assistantID: "assistant", answer: "Options", noteID: "verdict", note: "Stale")
            }
            #expect(try bridge.db.getMessagesBySession(sessionId: "A").count == 2)
        }
        let (bridge, scope) = try fixture()
        let stamp = try bridge.db.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
        let note = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "human", humanText: "Brainstorm",
            assistantID: "assistant", answer: "Options", noteID: "verdict", note: "Review")
        let sql = try #require(bridge.db.db)
        try sql.run("UPDATE sessions SET is_archived=1 WHERE id='A'")
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try bridge.db.isCommittedTaskGuidanceReviewNoteCurrent(note, body: "Review")
        }
    }

    @Test("Archived project is not an active review owner, even with unchanged session path")
    func retiredProjectRefusal() throws {
        let database = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: database)
        let root = "/synthetic/retired-review-project"
        try database.insertProject(id: root, name: "Synthetic", path: root)
        bridge.createSession(id: "A", projectId: root, title: "A", directory: root)
        let generation = try #require(database.startupReadReceipt)
        let scope = try database.readOrdinaryHistoryScope(sessionID: "A", expectedDirectory: root, expectedGeneration: generation)
        let stamp = try database.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: root)
        let sql = try #require(database.db)
        try sql.run("UPDATE projects SET archived_at=1 WHERE id=?", root)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try database.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: root)
        }
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            _ = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "user", humanText: "Ask",
                assistantID: "assistant", answer: "Answer", noteID: "verdict", note: "Stale")
        }
    }

    @Test("A fresh stamp alone cannot accept a wrong terminal body or replace a foreign row")
    func rejectsWrongPairOrForeignID() throws {
        let (bridge, scope) = try fixture()
        try bridge.db.insertMessage(id: "foreign", sessionId: "B", role: "system", content: "Do not replace")
        let stamp = try bridge.db.captureTaskGuidanceReviewPublication(scope: scope, projectRoot: nil)
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "human", humanText: "Brainstorm",
                assistantID: "assistant", answer: "Different", noteID: "verdict", note: "Stale")
        }
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            _ = try bridge.commitTaskGuidanceReviewNote(stamp: stamp, humanID: "human", humanText: "Brainstorm",
                assistantID: "assistant", answer: "Options", noteID: "foreign", note: "Stale")
        }
        #expect(try bridge.db.getMessagesBySession(sessionId: "A").count == 2)
        #expect(try bridge.db.getMessagesBySession(sessionId: "B").map { $0.content } == ["Do not replace"])
    }
}
