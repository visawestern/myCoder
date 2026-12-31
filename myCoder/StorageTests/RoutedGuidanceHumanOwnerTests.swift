import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("G-A6.05 actual routed original human")
struct RoutedGuidanceHumanOwnerTests {
    @Test("Owned text survives a real context audit and assistant shell; edited or newer human and foreign route denied")
    func exactHuman() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db)
        let root = "/synthetic/routed-guidance"
        let session = UUID().uuidString
        let userID = UUID().uuidString
        let raw = "สวัสดีค่ะ e\u{301}"
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: session, projectId: root, title: "Synthetic", directory: root)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let human = Message(id: userID, role: .user, content: raw,
                            parts: MessagePartsBuilder.displayParts(text: raw, images: []))
        try #require(bridge.saveMessageReportingFailure(human, sessionId: session))
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root, expectedGeneration: generation)
        let proof = try db.readTaskGuidanceLatestHuman(owner: scope.owner, expectedStorage: scope.storage,
            userID: userID, rawAuthoredText: raw)
        #expect(try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: false))
        let registry = try #require(try db.captureRoutedProjectRegistry(scope))
        #expect(try db.isRoutedProjectRegistryCurrent(registry))
        try db.insertMessagePart(id: "fixture-audit", messageId: userID, type: "compiled_context",
                                 content: "Synthetic compiled audit", sequenceOrder: 1)
        try db.insertMessage(id: "fixture-assistant", sessionId: session, role: "assistant", content: "Synthetic shell")
        #expect(!((try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: false))))
        #expect(try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true))
        try sql.run("UPDATE messages SET content=? WHERE id=?", "foreign model artifact", userID)
        #expect(!((try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true))))
        try sql.run("UPDATE messages SET content=? WHERE id=?", raw, userID)
        try sql.run("INSERT INTO session_routes(session_id,project_path,updated_at) VALUES(?,?,1)", session, "/synthetic/foreign")
        #expect(!((try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true))))
        try sql.run("DELETE FROM session_routes WHERE session_id=?", session)
        try sql.run("UPDATE sessions SET is_archived=1 WHERE id=?", session)
        let archived = try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true)
        #expect(!archived)
        #expect(!(try db.isRoutedProjectRegistryCurrent(registry)))
        try sql.run("UPDATE sessions SET is_archived=0 WHERE id=?", session)
        try sql.run("UPDATE projects SET archived_at=1 WHERE id=?", root)
        #expect(!(try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true)))
        #expect(!(try db.isRoutedProjectRegistryCurrent(registry)))
        try sql.run("UPDATE projects SET archived_at=NULL WHERE id=?", root)
        try db.insertSession(id: "managed-parent", projectId: root, title: "Synthetic parent", directory: root)
        try sql.run("UPDATE sessions SET parent_session_id=? WHERE id=?", "managed-parent", session)
        #expect(!(try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true)))
        #expect(!(try db.isRoutedProjectRegistryCurrent(registry)))
        try sql.run("UPDATE sessions SET parent_session_id=NULL,subagent_status=? WHERE id=?", "running", session)
        #expect(!(try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true)))
        #expect(!(try db.isRoutedProjectRegistryCurrent(registry)))
        try sql.run("UPDATE sessions SET subagent_status=NULL WHERE id=?", session)
        #expect(try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true))
        // Returning to the same visible owner cannot revive the retired routed
        // authorization after route/archive/child ownership changes.
        #expect(try !db.isRoutedProjectRegistryCurrent(registry))
        let freshRegistry = try #require(try db.captureRoutedProjectRegistry(scope))
        #expect(freshRegistry != registry)
        #expect(try db.isRoutedProjectRegistryCurrent(freshRegistry))
        try db.insertMessage(id: "fixture-newer", sessionId: session, role: "user", content: "A newer human")
        try sql.run("UPDATE messages SET created_at=? WHERE id=?", proof.createdAtSeconds + 1, "fixture-newer")
        #expect(!((try db.isRoutedGuidanceHumanCurrent(proof, rawPrompt: raw, allowsCompiledContext: true))))
    }
}
