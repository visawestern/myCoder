import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Expected task checked child: physical wire and storage CAS")
struct ExpectedTaskChildCASWireTests {
    private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let owner: ExpectedTaskChildOwner
        let root = "/synthetic/checked-child"
        let parent = "fixture-parent"
        let assignment = "Independent fixture assignment."
        let model = "fixture-model"

        init(trigger: String? = nil) throws {
            try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
            try #require(AppLog.scopedTestLogDestination != nil)
            let root = "/synthetic/checked-child", parent = "fixture-parent", model = "fixture-model"
            let manager = DatabaseManager.createInMemory()
            try #require(manager.isInMemory && manager.dbPath == ":memory:")
            db = manager
            bridge = DatabaseBridge(db: manager, projectHomeDirectory: URL(fileURLWithPath: root))
            try manager.insertProject(id: root, name: "Fixture", path: root)
            try manager.insertSession(id: parent, projectId: root, title: "Fixture", directory: root,
                                      modelId: model, providerId: "fixture-provider")
            let task = ExpectedTask(sessionID: parent, text: "Fixture directive", status: .runningParallel)
            try manager.insertExpectedTask(task)
            if let trigger {
                let sql = try #require(manager.db)
                try sql.execute(trigger)
            }
            let generation = try #require(manager.startupReadReceipt)
            let scope = try manager.readOrdinaryHistoryScope(sessionID: parent, expectedDirectory: root,
                                                            expectedGeneration: generation)
            let storage = try manager.captureComposerLaunchStorage(scope: scope, workspaceRoot: nil,
                expectedGeneration: generation)
            let route = try #require(try manager.expectedTaskOwnerRoute(scope: scope, taskID: task.id,
                authoredText: task.text, status: .runningParallel))
            owner = .init(scope: scope, persisted: storage, taskID: task.id, authoredText: task.text,
                          createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970), route: route)
        }

        func context(_ wire: Wire) throws -> SubagentRunner.Context {
            let endpoint = try #require(URL(string: "https://checked-child.invalid/v1"))
            var context = SubagentRunner.Context(parentSessionID: parent, projectKey: root, directory: root,
                projectRoot: root, transport: .openAICompatible(baseURL: endpoint, apiKey: "", model: model),
                allowedTools: [])
            context.requestDatabase = bridge
            context.expectedTaskChildOwner = owner
            let manager = db, capture = owner
            context.requestAuthorization = {
                guard try manager.isComposerLaunchStorageCurrent(capture.persisted),
                      try manager.expectedTaskOwnerRoute(scope: capture.scope, taskID: capture.taskID,
                        authoredText: capture.authoredText, status: .runningParallel) == capture.route
                else { throw CancellationError() }
            }
            context.requestQuotaProviders = []
            context.requestDiagnostics = .init(isEnabled: { false }, log: { _ in })
            context.directTransport = wire
            return context
        }

        func worker(_ wire: Wire) async throws -> (childID: String, text: String, failed: Bool) {
            let context = try context(wire)
            return await ExpectedTaskDispatcher.defaultWorker(description: "Fixture worker",
                prompt: assignment, context: context)
        }

        func childStatus(_ id: String) throws -> String? {
            let sql = try #require(db.db)
            return try sql.scalar("SELECT subagent_status FROM sessions WHERE id=? COLLATE BINARY", id) as? String
        }
    }

    @Test("Checked creation and response must both be physically persisted before terminal success")
    func actualPositive() async throws {
        let f = try Fixture()
        let wire = Wire()
        let result = try await f.worker(wire)
        #expect(!result.failed && result.text == Wire.response)
        #expect(await wire.posts == 1)
        #expect(try f.childStatus(result.childID) == "done")
        let rows = try f.db.getMessagesBySession(sessionId: result.childID)
        #expect(rows.map(\.role) == ["user", "assistant"])
        #expect(rows.map(\.content) == [f.assignment, Wire.response])
    }

    @Test("Child INSERT refusal never sends a model or creates an orphan assignment")
    func refusedChildNeverPosts() async throws {
        let f = try Fixture(trigger: """
            CREATE TRIGGER fixture_refuse_child BEFORE INSERT ON sessions
              WHEN NEW.parent_session_id IS NOT NULL BEGIN SELECT RAISE(ABORT,'fixture child denied'); END
            """)
        let wire = Wire()
        let result = try await f.worker(wire)
        #expect(result.failed && result.childID.isEmpty)
        #expect(await wire.posts == 0)
        let sql = try #require(f.db.db)
        #expect(try sql.scalar("SELECT count(*) FROM sessions WHERE parent_session_id IS NOT NULL") as? Int64 == 0)
        #expect(try sql.scalar("SELECT count(*) FROM messages") as? Int64 == 0)
    }

    @Test("An ignored assignment INSERT rolls back the fresh child before any physical request")
    func ignoredAssignmentNeverPosts() async throws {
        let f = try Fixture(trigger: """
            CREATE TRIGGER fixture_ignore_assignment BEFORE INSERT ON messages
              WHEN NEW.role='user' AND EXISTS(SELECT 1 FROM sessions
                WHERE id=NEW.session_id AND parent_session_id IS NOT NULL)
              BEGIN SELECT RAISE(IGNORE); END
            """)
        let wire = Wire()
        let result = try await f.worker(wire)
        #expect(result.failed && result.childID.isEmpty)
        #expect(await wire.posts == 0)
        let sql = try #require(f.db.db)
        #expect(try sql.scalar("SELECT count(*) FROM sessions WHERE parent_session_id IS NOT NULL") as? Int64 == 0)
        #expect(try sql.scalar("SELECT count(*) FROM messages") as? Int64 == 0)
        #expect(try sql.scalar("SELECT count(*) FROM message_parts") as? Int64 == 0)
    }

    @Test("A rejected foreign ordinary root cannot launch a child under the original parent")
    func foreignRootNeverPosts() async throws {
        let f = try Fixture()
        let wire = Wire()
        let valid = try f.context(wire)
        var foreign = SubagentRunner.Context(parentSessionID: f.parent, projectKey: f.root, directory: f.root,
            projectRoot: "/synthetic/other-project", transport: valid.transport, allowedTools: [])
        foreign.requestDatabase = valid.requestDatabase
        foreign.expectedTaskChildOwner = valid.expectedTaskChildOwner
        foreign.requestAuthorization = valid.requestAuthorization
        foreign.requestQuotaProviders = []
        foreign.requestDiagnostics = valid.requestDiagnostics
        foreign.directTransport = wire
        let result = await ExpectedTaskDispatcher.defaultWorker(description: "Fixture worker",
            prompt: f.assignment, context: foreign)
        #expect(result.failed && result.childID.isEmpty)
        #expect(await wire.posts == 0)
    }

    @Test("A recreated same-ID child cannot receive the late model reply or terminal status")
    func recreatedChildRefusesLateReply() async throws {
        let f = try Fixture()
        let wire = Wire(replaceChildIn: f.db)
        let result = try await f.worker(wire)
        #expect(result.failed && !result.childID.isEmpty)
        #expect(await wire.posts == 1)
        #expect(try f.childStatus(result.childID) == "running")
        let rows = try f.db.getMessagesBySession(sessionId: result.childID)
        #expect(rows.filter { $0.role == "assistant" }.isEmpty)
        #expect(rows.filter { $0.role == "user" }.map(\.content) == [f.assignment])
    }

    @Test("A refused reply or terminal update cannot be reported as done",
          arguments: [false, true])
    func storageFailureNeverSucceeds(refuseTerminal: Bool) async throws {
        let trigger = refuseTerminal ? """
            CREATE TRIGGER fixture_refuse_terminal BEFORE UPDATE OF subagent_status ON sessions
              WHEN NEW.parent_session_id IS NOT NULL AND NEW.subagent_status='done'
              BEGIN SELECT RAISE(ABORT,'fixture terminal denied'); END
            """ : """
            CREATE TRIGGER fixture_refuse_reply BEFORE INSERT ON messages
              WHEN NEW.role='assistant' BEGIN SELECT RAISE(ABORT,'fixture reply denied'); END
            """
        let f = try Fixture(trigger: trigger)
        let wire = Wire()
        let result = try await f.worker(wire)
        #expect(result.failed && !result.childID.isEmpty)
        #expect(await wire.posts == 1)
        let rows = try f.db.getMessagesBySession(sessionId: result.childID)
        #expect(rows.filter { $0.role == "assistant" }.map(\.content) == (refuseTerminal ? [Wire.response] : []))
        #expect(try f.childStatus(result.childID) == (refuseTerminal ? "running" : "failed"))
    }

    @Test("A terminal trigger rewriting the response rolls back the terminal status")
    func terminalRewriteRollsBack() async throws {
        let f = try Fixture(trigger: """
            CREATE TRIGGER fixture_terminal_rewrite AFTER UPDATE OF subagent_status ON sessions
              WHEN NEW.parent_session_id IS NOT NULL AND NEW.subagent_status='done'
              BEGIN DELETE FROM messages WHERE session_id=NEW.id AND role='assistant'; END
            """)
        let wire = Wire()
        let result = try await f.worker(wire)
        #expect(result.failed)
        #expect(await wire.posts == 1)
        #expect(try f.childStatus(result.childID) == "running")
        #expect(try f.db.getMessagesBySession(sessionId: result.childID).filter { $0.role == "assistant" }.map(\.content) == [Wire.response])
    }

    enum StreamFault: CaseIterable, Equatable, Sendable {
        case assignment, reply, tool, terminal

        var trigger: String {
            switch self {
            case .assignment:
                return """
                    CREATE TRIGGER fixture_stream_assignment AFTER INSERT ON messages
                      WHEN NEW.role='user' AND EXISTS(SELECT 1 FROM sessions
                        WHERE id=NEW.session_id AND parent_session_id IS NOT NULL)
                      BEGIN UPDATE messages SET is_streaming=1 WHERE id=NEW.id; END
                    """
            case .reply:
                return """
                    CREATE TRIGGER fixture_stream_reply AFTER INSERT ON messages
                      WHEN NEW.role='assistant' AND length(CAST(NEW.content AS BLOB))>0
                      BEGIN UPDATE messages SET is_streaming=1 WHERE id=NEW.id; END
                    """
            case .tool:
                return """
                    CREATE TRIGGER fixture_stream_tool AFTER INSERT ON messages
                      WHEN NEW.role='assistant' AND length(CAST(NEW.content AS BLOB))=0
                      BEGIN UPDATE messages SET is_streaming=1 WHERE id=NEW.id; END
                    """
            case .terminal:
                return """
                    CREATE TRIGGER fixture_stream_terminal AFTER UPDATE OF subagent_status ON sessions
                      WHEN NEW.parent_session_id IS NOT NULL AND NEW.subagent_status='done'
                      BEGIN UPDATE messages SET is_streaming=1
                        WHERE session_id=NEW.id AND role='assistant'; END
                    """
            }
        }
    }

    @Test("Exact bytes and finished flag alone cannot authorize a still-streaming child assignment, response or tool receipt",
          arguments: StreamFault.allCases)
    func nonstreamingChildReceipts(fault: StreamFault) async throws {
        // The trigger is installed before the exact owner/scope is captured, so a schema-cookie mismatch
        // cannot substitute for the actual row-readback/rollback behavior.
        let f = try Fixture(trigger: fault.trigger)
        defer { f.db.disconnectForReset() }
        let sql = try #require(f.db.db)
        if fault == .tool {
            let (child, witness) = try f.db.createExpectedTaskChild(owner: f.owner,
                title: "Fixture worker", assignment: f.assignment)
            #expect(throws: (any Error).self) {
                try f.db.appendExpectedTaskChildTool(name: "read_file", callID: "fixture-stream-tool",
                    result: "observed exact result", child: witness)
            }
            #expect(try f.childStatus(child.id) == "running")
            #expect(try f.db.getMessagesBySession(sessionId: child.id).map(\.role) == ["user"])
            #expect(try sql.scalar("SELECT count(*) FROM message_parts") as? Int64 == 0)
        } else {
            let wire = Wire()
            let result = try await f.worker(wire)
            #expect(result.failed)
            if fault == .assignment {
                #expect(result.childID.isEmpty)
                #expect(await wire.posts == 0)
                #expect(try sql.scalar("SELECT count(*) FROM sessions WHERE parent_session_id IS NOT NULL") as? Int64 == 0)
                #expect(try sql.scalar("SELECT count(*) FROM messages") as? Int64 == 0)
            } else {
                #expect(!result.childID.isEmpty)
                #expect(await wire.posts == 1)
                let rows = try f.db.getMessagesBySession(sessionId: result.childID)
                if fault == .reply {
                    #expect(try f.childStatus(result.childID) == "failed")
                    #expect(rows.map(\.role) == ["user"])
                } else {
                    #expect(try f.childStatus(result.childID) == "running")
                    #expect(rows.filter { $0.role == "assistant" }.map(\.content) == [Wire.response])
                }
            }
        }
        // The incomplete flags roll back; surviving assignment/response rows remain finished and nonstreaming.
        #expect(try sql.scalar("SELECT count(*) FROM messages WHERE is_streaming<>0 OR is_finished<>1") as? Int64 == 0)
    }

    @Test("A rewritten tool-result part rolls back both receipt rows and cannot be evidence")
    func toolRewriteRollsBack() throws {
        let f = try Fixture(trigger: """
            CREATE TRIGGER fixture_tool_rewrite AFTER INSERT ON message_parts
              WHEN NEW.type='tool_call' BEGIN UPDATE message_parts SET tool_result='altered' WHERE id=NEW.id; END
            """)
        let (child, witness) = try f.db.createExpectedTaskChild(owner: f.owner,
            title: "Fixture worker", assignment: f.assignment)
        #expect(throws: Error.self) {
            try f.db.appendExpectedTaskChildTool(name: "read_file", callID: "fixture-call",
                result: "observed exact result", child: witness)
        }
        #expect(try f.db.getMessagesBySession(sessionId: child.id).map(\.content) == [f.assignment])
        let sql = try #require(f.db.db)
        #expect(try sql.scalar("SELECT count(*) FROM message_parts") as? Int64 == 0)
    }

    @MainActor private final class EvidenceBox {
        var values: [ExpectedTaskTerminalEvidence] = []
    }

    @Test("Actual checked child produces a terminal receipt only for its durable original response",
          arguments: [false, true])
    func actualTerminalEvidenceCapture(replacedChild: Bool) async throws {
        let f = try Fixture()
        let wire = Wire(replaceChildIn: replacedChild ? f.db : nil)
        let box = EvidenceBox()
        var context = try f.context(wire)
        context.expectedTaskTerminalEvidenceSink = { box.values.append($0) }
        let result = await ExpectedTaskDispatcher.defaultWorker(description: "Fixture worker",
            prompt: f.assignment, context: context)
        #expect(await wire.posts == 1)
        if replacedChild {
            #expect(result.failed && box.values.isEmpty)
        } else {
            #expect(!result.failed && box.values.count == 1)
            let evidence = try #require(box.values.first)
            #expect(evidence.childID == result.childID && evidence.text == Wire.response)
            #expect(try f.db.isExpectedTaskChildTerminalCurrent(evidence.receipt))
        }
    }

    @Test("The exact checked terminal receipt cannot be delivered twice")
    func terminalEvidenceOneUse() async throws {
        let f = try Fixture()
        let wire = Wire()
        let context = try f.context(wire)
        let (child, owned) = try #require(SubagentRunner.makeExpectedTaskChild(description: "Fixture worker",
            prompt: f.assignment, context: context))
        let result = await SubagentRunner.runChild(child, description: "Fixture worker",
            prompt: f.assignment, context: owned)
        try #require(!result.failed)
        let execution = try #require(owned.expectedTaskChild)
        let box = EvidenceBox()
        let sink: ExpectedTaskTerminalEvidenceSink = { box.values.append($0) }
        let accepted = execution.deliverSuccessfulTerminalEvidence(to: sink)
        #expect(accepted)
        let duplicate = execution.deliverSuccessfulTerminalEvidence(to: sink)
        #expect(!duplicate)
        #expect(box.values.count == 1 && box.values.first?.text == Wire.response)
    }

    private actor Wire: DirectChatTransport {
        static let response = "Verified fixture report."
        private(set) var posts = 0
        private let replacementDB: DatabaseManager?

        init(replaceChildIn database: DatabaseManager? = nil) { replacementDB = database }

        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
            guard url == "https://checked-child.invalid/v1/chat/completions", posts == 0,
                  headers["Authorization"] == nil else { Issue.record("Unexpected outbound fixture request"); return nil }
            posts += 1
            do {
                if let replacementDB { try replaceSameChild(replacementDB) }
                return (200, try JSONSerialization.data(withJSONObject: ["choices": [
                    ["message": ["role": "assistant", "content": Self.response], "finish_reason": "stop"]]]))
            } catch { Issue.record(error); return nil }
        }

        func get(url: String, headers: [String: String]) async -> (Int, Data)? {
            Issue.record("Unexpected fixture GET")
            return nil
        }

        /// Same id, rowid, timestamp and assignment are recreated; permanent incarnation must differ.
        private func replaceSameChild(_ db: DatabaseManager) throws {
            let sql = try #require(db.db)
            try sql.transaction(.immediate) {
                let child = try sql.prepare("""
                    SELECT rowid,id,project_id,title,created_at,updated_at,directory,parent_session_id
                    FROM sessions WHERE parent_session_id IS NOT NULL LIMIT 1
                    """)
                let row = try #require(try child.failableNext())
                try #require(try child.failableNext() == nil)
                let id = try #require(row[1] as? String)
                let assignment = try sql.prepare("SELECT rowid,id,content,created_at FROM messages WHERE session_id=? AND role='user'", id)
                let a = try #require(try assignment.failableNext())
                try #require(try assignment.failableNext() == nil)
                try sql.run("DELETE FROM sessions WHERE id=?", id)
                try sql.run("""
                    INSERT INTO sessions(rowid,id,project_id,title,created_at,updated_at,directory,parent_session_id,subagent_status)
                    VALUES(?,?,?,?,?,?,?,?,'running')
                    """, row[0], row[1], row[2], row[3], row[4], row[5], row[6], row[7])
                if try sql.scalar("SELECT 1 FROM messages WHERE id=?", a[1]) == nil {
                    try sql.run("""
                        INSERT INTO messages(rowid,id,session_id,role,content,created_at,is_finished)
                        VALUES(?,?,?,'user',?,?,1)
                        """, a[0], a[1], id, a[2], a[3])
                }
            }
        }
    }
}
