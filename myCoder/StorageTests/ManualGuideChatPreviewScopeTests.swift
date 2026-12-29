import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Exact ordinary local guide chooser scope", .serialized)
struct ManualGuideChatPreviewScopeTests {
    @Test("Exact project is read-only; same-ID replacement and foreign manager revoke old display receipt")
    func projectOwner() throws {
        let db = DatabaseManager.createInMemory()
        let root = "/synthetic/project-é"
        let project = "synthetic-project"
        try db.insertProject(id: project, name: "Synthetic", path: root)
        try db.insertSession(id: "chat", projectId: project, title: "Synthetic", directory: root)
        let scope = try #require(ManualGuideChatPreviewScope(sessionID: "chat", projectID: project,
                                                              projectRoot: root, sessionDirectory: root))
        let storage = try stamp(db)
        let sql = try #require(db.db)
        try sql.execute("PRAGMA query_only=ON")
        let writes = sql.totalChanges
        let captured = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: storage)
        let receipt = try #require(captured)
        #expect(try db.isManualGuideChatPreviewCurrent(receipt))
        #expect(sql.totalChanges == writes)
        let wrongProject = try #require(ManualGuideChatPreviewScope(sessionID: "chat", projectID: "foreign",
                                                                     projectRoot: root, sessionDirectory: root))
        #expect(try db.captureManualGuideChatPreview(scope: wrongProject, expectedStorage: storage) == nil)
        let alias = try #require(ManualGuideChatPreviewScope(sessionID: "chat", projectID: project,
                                                              projectRoot: "/synthetic/project-e\u{301}", sessionDirectory: root))
        #expect(try db.captureManualGuideChatPreview(scope: alias, expectedStorage: storage) == nil)
        try sql.execute("PRAGMA query_only=OFF")
        try sql.run("DELETE FROM sessions WHERE id='chat'")
        try db.insertSession(id: "chat", projectId: project, title: "Synthetic", directory: root)
        #expect(try !db.isManualGuideChatPreviewCurrent(receipt))
        let fresh = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: storage)
        #expect(fresh != nil && fresh != receipt)
        let foreign = DatabaseManager.createInMemory()
        #expect(try !foreign.isManualGuideChatPreviewCurrent(receipt))
        try sql.run("UPDATE sessions SET is_archived=1 WHERE id='chat'")
        #expect(try db.captureManualGuideChatPreview(scope: scope, expectedStorage: storage) == nil)
    }

    @Test("Actual reserved standalone chat accepts nil workspace and explicit group; ambiguous and empty routes refuse")
    func standaloneOwner() throws {
        let db = DatabaseManager.createInMemory()
        let sentinel = ChatSession.standaloneProjectKey
        try db.insertSession(id: "standalone-chat", projectId: sentinel, title: "Synthetic", directory: sentinel)
        let storage = try stamp(db)
        let noWorkspace = try #require(ManualGuideChatPreviewScope(sessionID: "standalone-chat", projectID: nil,
                                                                   projectRoot: nil, sessionDirectory: sentinel))
        let group = try #require(ManualGuideChatPreviewScope(sessionID: "standalone-chat", projectID: sentinel,
                                                               projectRoot: sentinel, sessionDirectory: sentinel))
        #expect(noWorkspace == group)
        let captured = try db.captureManualGuideChatPreview(scope: noWorkspace, expectedStorage: storage)
        let receipt = try #require(captured)
        let same = try db.captureManualGuideChatPreview(scope: group, expectedStorage: storage)
        #expect(same == receipt)
        #expect(ManualGuideChatPreviewScope(sessionID: "standalone-chat", projectID: nil,
                                            projectRoot: sentinel, sessionDirectory: sentinel) == nil)
        #expect(ManualGuideChatPreviewScope(sessionID: "standalone-chat", projectID: nil,
                                            projectRoot: nil, sessionDirectory: "") == nil)
        #expect(ManualGuideChatPreviewScope(sessionID: "standalone-chat", projectID: nil,
                                            projectRoot: nil, sessionDirectory: "/foreign") == nil)
        try db.reset()
        #expect(try !db.isManualGuideChatPreviewCurrent(receipt))
    }

    @Test("A second connection's intervening write revokes the display even if the owner tuple is restored")
    func externalWrite() throws {
        let scratch = try TestDatabaseScratch.directory("manual-guide-chat-owner")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let db = DatabaseManager(preparingAt: url)
        defer { db.disconnectForReset() }
        let sentinel = ChatSession.standaloneProjectKey
        try db.insertSession(id: "owned", projectId: sentinel, title: "Original", directory: sentinel)
        let scope = try #require(ManualGuideChatPreviewScope(sessionID: "owned", projectID: nil,
                                                              projectRoot: nil, sessionDirectory: sentinel))
        let storage = try stamp(db)
        let captured = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: storage)
        let receipt = try #require(captured)
        do {
            let external = try Connection(url.path)
            try external.run("UPDATE sessions SET title='Changed' WHERE id='owned'")
            try external.run("UPDATE sessions SET title='Original' WHERE id='owned'")
        }
        #expect(try !db.isManualGuideChatPreviewCurrent(receipt))
        let current = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: storage)
        #expect(current != nil && current != receipt)
    }

    private func stamp(_ db: DatabaseManager) throws -> LocalCommandStorageStamp {
        let generation = try #require(db.startupReadReceipt)
        let captured = db.localCommandStorageStamp(expectedGeneration: generation)
        return try #require(captured)
    }
}
