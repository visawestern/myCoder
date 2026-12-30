import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Unsent point settlement compare-and-swap")
struct TaskGuidancePointSettlementCASTests {
    private struct Fixture {
        let db: DatabaseManager
        let observer: Connection
        let owner: OrdinaryStoredHistoryOwner
        let scope: OrdinaryStoredHistoryScope
        let expected: TaskGuidancePointExpected
        let captured: TaskGuidancePointStoredObservation
        let reportPartID: String
        let compiledPartID: String

        init(scratch: URL) throws {
            let file = scratch.appendingPathComponent("settlement.sqlite")
            let project = scratch.appendingPathComponent("Project")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
            let root = project.path
            let db = DatabaseManager(preparingAt: file)
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
            try db.insertProject(id: root, name: "Synthetic", path: root)
            try db.insertSession(id: "fixture-chat", projectId: root, title: "Point CAS", directory: root)
            let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-chat", storedProjectID: root, storedDirectory: root)
            let generation = try #require(db.startupReadReceipt)
            let scope = try db.readOrdinaryHistoryScope(sessionID: owner.sessionID, expectedDirectory: root, expectedGeneration: generation)
            let prompt = "Explain synthetic project"
            let when = Date(timeIntervalSince1970: 100)
            let request = PointRequestSnapshot(requestID: "fixture-request", userID: "fixture-human",
                assistantID: "fixture-assistant", mode: .pointContext, recordedAt: when,
                sessionID: owner.sessionID, projectRoot: root, prompt: prompt, materials: [], sources: [], omitted: 0)
            var send = MessageSendInfo(modelID: "fixture", providerID: "fixture", tools: [], sentAt: when)
            send.recordedContextCollection = .init(mode: .pointContext, enteredPointCollection: true, observedAt: when)
            send.pointRequest = request
            let human = Message(id: request.userID, role: .user, content: prompt,
                parts: [.text(prompt), .compiledContext("synthetic packet")], isFinished: true,
                sendInfo: send, contextSummary: "synthetic summary")
            let notice = Message(id: "fixture-notice", role: .system, content: "synthetic notice", isFinished: true)
            let report = ContextAssemblyReport(entries: [], summary: "synthetic report")
            let shell = Message(id: request.assistantID, role: .assistant, content: "", isStreaming: true,
                                parts: [.contextAssembly(report)])
            try #require(bridge.saveMessageReportingFailure(human, sessionId: owner.sessionID))
            try #require(bridge.saveMessageReportingFailure(notice, sessionId: owner.sessionID))
            try #require(bridge.saveMessageReportingFailure(shell, sessionId: owner.sessionID))
            let expected = TaskGuidancePointExpected(request: request, rawPrompt: prompt, compiledContext: "synthetic packet",
                             contextSummary: "synthetic summary", knownNotice: notice, assistantReport: report)
            let observer = try Connection(file.path)
            try observer.run("UPDATE messages SET created_at=100 WHERE id='fixture-human'")
            try observer.run("UPDATE messages SET created_at=200 WHERE id='fixture-notice'")
            try observer.run("UPDATE messages SET created_at=300 WHERE id='fixture-assistant'")
            let captured = try db.readTaskGuidancePointStored(owner: owner, expectedStorage: scope.storage, expected: expected)
            let observedReport = try observer.scalar("SELECT id FROM message_parts WHERE message_id='fixture-assistant' AND type='context_assembly'") as? String
            let reportPartID = try #require(observedReport)
            let observedCompiled = try observer.scalar("SELECT id FROM message_parts WHERE message_id='fixture-human' AND type='compiled_context'") as? String
            let compiledPartID = try #require(observedCompiled)
            self.db = db
            self.observer = observer
            self.owner = owner
            self.scope = scope
            self.expected = expected
            self.captured = captured
            self.reportPartID = reportPartID
            self.compiledPartID = compiledPartID
        }

        func refusesStale() throws {
            #expect(throws: OrdinaryStoredHistoryReadError.self) {
                try db.retireTaskGuidancePointUnsent(captured, expected: expected, reason: "unsent synthetic")
            }
            let state = try observer.scalar("SELECT content FROM messages WHERE id='fixture-assistant'") as? String
            #expect(state == "")
            #expect(try observer.scalar("SELECT is_finished FROM messages WHERE id='fixture-assistant'") as? Int64 == 0)
        }
    }

    @Test("A changed persisted shell, part identity or owner cannot inherit the old local retirement")
    func staleSuffixAndOwner() throws {
        let scratch = try TestDatabaseScratch.directory("point-settlement-cas")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let f = try Fixture(scratch: scratch)
        defer { f.db.disconnectForReset() }

        try f.observer.run("UPDATE messages SET is_streaming=1 WHERE id='fixture-assistant'")
        try f.refusesStale()
        #expect(try f.observer.scalar("SELECT is_streaming FROM messages WHERE id='fixture-assistant'") as? Int64 == 1)
        try f.observer.run("UPDATE messages SET is_streaming=0 WHERE id='fixture-assistant'")

        try f.observer.run("UPDATE messages SET metadata=? WHERE id='fixture-assistant'", "{\"syntheticRevision\":2}")
        try f.refusesStale()
        try f.observer.run("UPDATE messages SET metadata=NULL WHERE id='fixture-assistant'")

        try f.observer.run("UPDATE message_parts SET id='replaced-report' WHERE id=?", f.reportPartID)
        try f.refusesStale()
        try f.observer.run("UPDATE message_parts SET id=? WHERE id='replaced-report'", f.reportPartID)

        try f.observer.run("UPDATE message_parts SET id='replaced-compiled' WHERE id=?", f.compiledPartID)
        try f.refusesStale()
        try f.observer.run("UPDATE message_parts SET id=? WHERE id='replaced-compiled'", f.compiledPartID)

        try f.observer.run("UPDATE messages SET created_at=created_at-1 WHERE id='fixture-notice'")
        try f.refusesStale()
        try f.observer.run("UPDATE messages SET created_at=created_at+1 WHERE id='fixture-notice'")

        let foreign = scratch.appendingPathComponent("Foreign").path
        try f.observer.run("INSERT INTO session_routes(session_id,project_path,updated_at) VALUES(?,?,1)",
                           f.owner.sessionID, foreign)
        try f.refusesStale()
        try f.observer.run("DELETE FROM session_routes WHERE session_id=?", f.owner.sessionID)
        try f.observer.run("UPDATE projects SET path=? WHERE id=?", foreign, f.owner.storedProjectID)
        try f.refusesStale()
        try f.observer.run("UPDATE projects SET path=? WHERE id=?", f.owner.storedDirectory, f.owner.storedProjectID)

        try f.db.retireTaskGuidancePointUnsent(f.captured, expected: f.expected, reason: "unsent synthetic")
        #expect(try f.observer.scalar("SELECT content FROM messages WHERE id='fixture-assistant'") as? String == "unsent synthetic")
        #expect(try f.observer.scalar("SELECT is_finished FROM messages WHERE id='fixture-assistant'") as? Int64 == 1)
        #expect(try f.observer.scalar("SELECT id FROM message_parts WHERE message_id='fixture-assistant'") as? String == f.reportPartID)
        #expect(throws: OrdinaryStoredHistoryReadError.self) {
            try f.db.retireTaskGuidancePointUnsent(f.captured, expected: f.expected, reason: "replacement not allowed")
        }
    }
}
