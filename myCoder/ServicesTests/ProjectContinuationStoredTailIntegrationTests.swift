import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Exercise the same owner-bound bounded storage projection used by point
/// context preparation, rather than presenting arbitrary in-memory messages
/// as historical evidence. The only files are a fresh synthetic SQLite DB.
@MainActor
@Suite("Persisted interrupted project continuation admission")
struct ProjectContinuationStoredTailIntegrationTests {
    private final class Fixture {
        let directory: URL
        let file: URL
        let owner: OrdinaryStoredHistoryOwner
        let foreignOwner: OrdinaryStoredHistoryOwner
        var database: DatabaseManager
        var bridge: DatabaseBridge

        init() throws {
            let fm = FileManager.default
            let directory = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
                "mycoder-point-continuation-" + UUID().uuidString, isDirectory: true)
            let file = directory.appendingPathComponent("fixture.sqlite")
            let root = directory.appendingPathComponent("project", isDirectory: true)
            let foreignRoot = directory.appendingPathComponent("foreign", isDirectory: true)
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                try fm.createDirectory(at: root, withIntermediateDirectories: false)
                try fm.createDirectory(at: foreignRoot, withIntermediateDirectories: false)
                let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-a", storedProjectID: root.path, storedDirectory: root.path)
                let foreignOwner = OrdinaryStoredHistoryOwner(sessionID: "fixture-b", storedProjectID: foreignRoot.path,
                                     storedDirectory: foreignRoot.path)
                let database = DatabaseManager(preparingAt: file)
                let bridge = DatabaseBridge(db: database, projectHomeDirectory: root)
                self.directory = directory
                self.file = file
                self.owner = owner
                self.foreignOwner = foreignOwner
                self.database = database
                self.bridge = bridge
                for scope in [owner, foreignOwner] {
                    try database.insertProject(id: scope.storedProjectID, name: scope.sessionID,
                                               path: scope.storedDirectory)
                    try database.insertSession(id: scope.sessionID, projectId: scope.storedProjectID,
                        title: scope.sessionID, directory: scope.storedDirectory)
                }
                for index in 0..<8 {
                    try save(.init(id: "old-u-\(index)", role: .user, content: "old-user-\(index)",
                                   isFinished: true), session: owner.sessionID)
                    try save(.init(id: "old-a-\(index)", role: .assistant, content: "old-answer-\(index)",
                                   isFinished: true), session: owner.sessionID)
                }
                try save(.init(id: "prior-user", role: .user, content: "Synthetic original task",
                               isFinished: true), session: owner.sessionID)
                var interrupted = Message(id: "interrupted", role: .assistant, content: "STALE_BODY",
                    parts: [.text("OLDER_VISIBLE"), .reasoning("PRIVATE_REASONING_PART"),
                            .toolCall(name: "read_file", args: "path=synthetic", result: "FOREIGN_TOOL_RESULT",
                                      callID: "fixture-tool"), .text("LATEST_VISIBLE_DRAFT")],
                    reasoning: "PRIVATE_REASONING_COLUMN", isFinished: false)
                interrupted.finishInterrupted()
                try save(interrupted, session: owner.sessionID)
                try save(.init(id: "foreign-user", role: .user, content: "FOREIGN_OTHER_TASK", isFinished: true),
                         session: foreignOwner.sessionID)
                var foreign = Message(id: "foreign-reply", role: .assistant, content: "foreign",
                                      parts: [.text("FOREIGN_OTHER_DRAFT")])
                foreign.finishInterrupted()
                try save(foreign, session: foreignOwner.sessionID)
            } catch {
                // Only clean up the directory freshly created by this fixture.
                // best-effort: cleanup cannot replace the fixture initialization error.
                try? fm.removeItem(at: directory)
                throw error
            }
        }

        /// Write using the real transactional body/parts/metadata persistence.
        /// - Input: synthetic message and exact destination session.
        /// - Output: persisted message or test error.
        /// - What: exercise the same bridge write as chat reply delivery.
        /// - Dependencies: DatabaseBridge.saveMessageReportingFailure.
        func save(_ message: Message, session: String) throws {
            try #require(bridge.saveMessageReportingFailure(message, sessionId: session))
        }

        /// - Input: current isolated open SQLite database.
        /// - Output: generation and schema identity for the bounded read.
        /// - What: never assume a previous connection's stamp remains current.
        /// - Dependencies: DatabaseStartupReadReceipt, localCommandStorageStamp.
        func stamp() throws -> LocalCommandStorageStamp {
            let generation = try #require(database.startupReadReceipt)
            return try #require(database.localCommandStorageStamp(expectedGeneration: generation))
        }

        /// - Input: the fixture file already populated with synthetic rows.
        /// - Output: fresh prepared connection to the same file.
        /// - What: exercise true storage reload, not resident UI cache.
        /// - Dependencies: DatabaseManager, DatabaseBridge.
        func reopen() {
            database.disconnectForReset()
            database = DatabaseManager(preparingAt: file)
            bridge = DatabaseBridge(db: database, projectHomeDirectory: URL(fileURLWithPath: owner.storedDirectory))
        }

        /// - Input: unique fixture directory created by this test alone.
        /// - Output: no remaining fixture resources.
        /// - What: disconnect before removing its own temporary test directory only.
        /// - Dependencies: FileManager.
        func cleanup() {
            database.disconnectForReset()
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("Synthetic continuation fixture cleanup failed: \(error)") }
        }
    }

    /// - Input: actual persisted tail for an exact registered owner.
    /// - Output: typed nonordinary evidence or empty.
    /// - What: use the same selector as direct send preparation.
    /// - Dependencies: ProjectContinuationEvidence.
    private func selected(_ rows: [Message], prompt: String = "continue",
                          mode: ContextMode = .orchestrator, currentID: String? = nil) -> [ChatHistoryBuilder.Turn] {
        ProjectContinuationEvidence.prior(prompt, mode: mode, rows: rows, currentID: currentID)
    }

    @Test("Latest interrupted visible draft survives a true reopen; no old body, tool result or foreign chat")
    func latestPersistedDraftAfterReopen() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        f.reopen()
        let stamp = try f.stamp()
        let tail = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(tail.rows.count <= 3)
        #expect(tail.rows.suffix(2).map(\.id) == ["prior-user", "interrupted"])
        #expect(tail.rows.last?.wasInterrupted == true)
        #expect(tail.rows.last?.isFinished == true)
        #expect(tail.rows.last?.isStreaming == false)
        for mode in [ContextMode.pointContext, .orchestrator] {
            let evidence = selected(tail.rows, mode: mode)
            #expect(evidence.map(\.evidence) == [.interruptedProjectRequest, .interruptedProjectDraft])
            #expect(evidence.first?.content == "Synthetic original task")
            let draft = try #require(evidence.last?.content)
            #expect(draft.contains("LATEST_VISIBLE_DRAFT"))
            #expect(!draft.contains("OLDER_VISIBLE"))
            #expect(!draft.contains("STALE_BODY"))
            #expect(!draft.contains("PRIVATE_REASONING"))
            #expect(!draft.contains("FOREIGN_"))
            #expect(!draft.contains("old-answer-"))
            #expect(ChatHistoryBuilder.history(from: evidence).isEmpty)
        }
        #expect(selected(tail.rows, mode: .normal).isEmpty)
        #expect(selected(tail.rows, prompt: "new unrelated task").isEmpty)
        let other = try await f.bridge.prepareProjectContinuationTail(owner: f.foreignOwner, expectedStorage: stamp)
        let otherDraft = try #require(selected(other.rows).last?.content)
        #expect(otherDraft.contains("FOREIGN_OTHER_DRAFT"))
        #expect(!otherDraft.contains("LATEST_VISIBLE_DRAFT"))
    }

    @Test("Only the actual optimistic latest user row can delimit a prior interrupted pair")
    func existingCurrentRequestAndNewerPersistedTask() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let stamp = try f.stamp()
        let before = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(!selected(before.rows).isEmpty)
        #expect(await f.bridge.isProjectContinuationTailCurrent(before))
        try f.save(.init(id: "current-user", role: .user, content: "continue", isFinished: true),
                   session: f.owner.sessionID)
        let current = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(current.rows.count == 3)
        #expect(!(await f.bridge.isProjectContinuationTailCurrent(before)))
        #expect(await f.bridge.isProjectContinuationTailCurrent(current))
        #expect(current.rows.map(\.id) == ["prior-user", "interrupted", "current-user"])
        #expect(selected(current.rows).isEmpty)
        #expect(selected(current.rows, currentID: "prior-user").isEmpty)
        #expect(selected(current.rows, currentID: "absent").isEmpty)
        #expect(selected(current.rows, prompt: "continue!", currentID: "current-user").isEmpty)
        #expect(selected(current.rows, currentID: "current-user").map(\.evidence)
            == [.interruptedProjectRequest, .interruptedProjectDraft])
        // In-place edit of the same latest human row (same physical identity)
        // invalidates the earlier evidence even without a new tail row.
        try f.save(.init(id: "current-user", role: .user, content: "continue?", isFinished: true),
                   session: f.owner.sessionID)
        #expect(!(await f.bridge.isProjectContinuationTailCurrent(current)))
        let edited = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(await f.bridge.isProjectContinuationTailCurrent(edited))
        #expect(edited.rows.map(\.id) == current.rows.map(\.id))
        #expect(selected(edited.rows, currentID: "current-user").isEmpty)
        #expect(!selected(edited.rows, prompt: "continue?", currentID: "current-user").isEmpty)
        // A loaded stale tail is still positive data in isolation; the real
        // bounded re-read must see the newly persisted completed answer.
        try f.save(.init(id: "current-answer", role: .assistant, content: "Completed",
                         parts: [.text("NEW_COMPLETED_REPLY")], isFinished: true), session: f.owner.sessionID)
        let newer = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(newer.rows.suffix(2).map(\.id) == ["current-user", "current-answer"])
        #expect(!(await f.bridge.isProjectContinuationTailCurrent(edited)))
        #expect(await f.bridge.isProjectContinuationTailCurrent(newer))
        #expect(selected(newer.rows).isEmpty)
        #expect(selected(newer.rows, currentID: "current-user").isEmpty)
        #expect(!selected(before.rows).isEmpty)
    }

    @Test("Persisted streaming rows cannot become an interrupted continuation; human finish is presentation-only")
    func contradictoryPersistedRows() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let stamp = try f.stamp()
        let before = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(!selected(before.rows).isEmpty)
        let sql = try #require(f.database.db)
        try sql.run("UPDATE messages SET is_streaming=1 WHERE id='interrupted'")
        let live = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(live.rows.last?.isStreaming == true)
        #expect(selected(live.rows).isEmpty)
        #expect(!before.sameEvidence(as: live))
        try sql.run("UPDATE messages SET is_streaming=0 WHERE id='interrupted'")
        // Real app user rows can retain the assistant-oriented is_finished
        // default false; that flag is not evidence of missing human authorship.
        try sql.run("UPDATE messages SET is_finished=0 WHERE id='prior-user'")
        let human = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(human.rows.dropLast().last?.isFinished == false)
        #expect(!selected(human.rows).isEmpty)
        try sql.run("UPDATE messages SET is_streaming=1 WHERE id='prior-user'")
        let streamingHuman = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(streamingHuman.rows.dropLast().last?.isStreaming == true)
        #expect(selected(streamingHuman.rows).isEmpty)
    }

    @Test("A malformed latest text part or changed schema cannot revive old bounded draft evidence")
    func latestPartAndSchemaStamp() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let stamp = try f.stamp()
        let before = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        let sql = try #require(f.database.db)
        // Same latest text; changing its physical sequence still revokes the
        // exact source witness without relying on the display feed.
        try sql.run("""
            UPDATE message_parts SET sequence_order=sequence_order+20
            WHERE rowid=(SELECT rowid FROM message_parts WHERE message_id='interrupted' AND type='text'
                         ORDER BY sequence_order DESC,rowid DESC LIMIT 1)
            """)
        let changed = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(!before.sameEvidence(as: changed))
        #expect(!(await f.bridge.isProjectContinuationTailCurrent(before)))
        try f.database.insertMessagePart(id: "latest-null", messageId: "interrupted", type: "text",
                                         content: nil, sequenceOrder: 9999)
        do {
            _ = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
            Issue.record("Null latest text was skipped in favor of stale earlier evidence")
        } catch {
            #expect(error as? OrdinaryStoredHistoryReadError == .invalidRecord)
        }
        // Remove only the synthetic malformed row and then alter this
        // fixture's schema cookie without changing its startup generation.
        try sql.run("DELETE FROM message_parts WHERE id='latest-null'")
        let restored = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        try sql.execute("CREATE INDEX continuation_synthetic_schema_cookie ON messages(session_id)")
        #expect(f.database.startupReadReceipt == stamp.generation)
        #expect(!(await f.bridge.isProjectContinuationTailCurrent(restored)))
    }

    @Test("Oversized latest stored evidence is denied, never clipped or replaced by older draft")
    func oversizedRawFieldAndPart() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let stamp = try f.stamp()
        let sql = try #require(f.database.db)
        let before = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(!selected(before.rows).isEmpty)
        let enormous = String(repeating: "x", count: 1_048_577)
        try sql.run("UPDATE messages SET content=? WHERE id='interrupted'", enormous)
        do {
            _ = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
            Issue.record("Oversized latest body returned stale or truncated continuation evidence")
        } catch {
            #expect(error as? OrdinaryStoredHistoryReadError == .invalidRecord)
        }
        try sql.run("UPDATE messages SET content='STALE_BODY', reasoning=? WHERE id='interrupted'", enormous)
        do {
            _ = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
            Issue.record("Oversized nullable reasoning was silently treated as absent")
        } catch {
            #expect(error as? OrdinaryStoredHistoryReadError == .invalidRecord)
        }
        try sql.run("UPDATE messages SET reasoning='PRIVATE_REASONING_COLUMN' WHERE id='interrupted'")
        let originalMetadata = try #require(try sql.scalar("SELECT metadata FROM messages WHERE id='interrupted'") as? String)
        try sql.run("UPDATE messages SET metadata=? WHERE id='interrupted'", enormous)
        do {
            _ = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
            Issue.record("Oversized nullable metadata was silently treated as absent")
        } catch {
            #expect(error as? OrdinaryStoredHistoryReadError == .invalidRecord)
        }
        try sql.run("UPDATE messages SET metadata=? WHERE id='interrupted'", originalMetadata)
        try f.database.insertMessagePart(id: "latest-oversized", messageId: "interrupted", type: "text",
                                         content: enormous, sequenceOrder: 9999)
        do {
            _ = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
            Issue.record("Oversized latest part selected an earlier valid draft")
        } catch {
            #expect(error as? OrdinaryStoredHistoryReadError == .invalidRecord)
        }
        #expect(!(await f.bridge.isProjectContinuationTailCurrent(before)))
        try sql.run("DELETE FROM message_parts WHERE id='latest-oversized'")
        // Every selected individual value is below the 1 MiB field ceiling,
        // but the three immediate rows together exceed the 4 MiB aggregate.
        let withinField = String(repeating: "y", count: 900_000)
        try sql.run("""
            UPDATE messages SET content=?,reasoning=?
            WHERE id IN ('old-a-7','prior-user','interrupted')
            """, withinField, withinField)
        do {
            _ = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
            Issue.record("Aggregate source limit admitted individually valid over-budget fields")
        } catch {
            #expect(error as? OrdinaryStoredHistoryReadError == .invalidRecord)
        }
    }

    @Test("Actual physical dispatch rechecks exact prior pair after only the intended current shell and notice")
    func physicalDispatchSuffix() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let stamp = try f.stamp()
        try f.save(.init(id: "current-user", role: .user, content: "continue", isFinished: false),
                   session: f.owner.sessionID)
        let tail = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        #expect(tail.rows.map(\.id) == ["prior-user", "interrupted", "current-user"])
        #expect(!selected(tail.rows, currentID: "current-user").isEmpty)
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant"))
        let assistant = Message(id: "new-assistant", role: .assistant, content: "", isFinished: false)
        let notice = TurnNoticeBuilder.warningNotice("Synthetic known warning")
        try f.save(notice, session: f.owner.sessionID)
        try f.save(assistant, session: f.owner.sessionID)
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant"))
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "wrong", knownNotice: notice))
        #expect(f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant", knownNotice: notice))
        // Active assistant output and tool cards may subsequently grow; no
        // active body/part evidence becomes prior interrupted history.
        try f.save(.init(id: "new-assistant", role: .assistant, content: "New streamed output",
            parts: [.toolCall(name: "inspect", args: "{}", result: "Current result", callID: "new")],
            isFinished: false), session: f.owner.sessionID)
        #expect(f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant", knownNotice: notice))
        try f.save(.init(id: notice.id, role: .system, content: "Unexpected changed notice", isFinished: true),
            session: f.owner.sessionID)
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant", knownNotice: notice))
        try f.save(notice, session: f.owner.sessionID)
        try f.save(.init(id: "unexpected-row", role: .system, content: "Unexpected extra suffix", isFinished: true),
            session: f.owner.sessionID)
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant", knownNotice: notice))
        try f.database.deleteMessage(id: "unexpected-row")
        #expect(f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant", knownNotice: notice))
        try f.save(.init(id: "prior-user", role: .user, content: "Changed old task", isFinished: false),
                   session: f.owner.sessionID)
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant", knownNotice: notice))
        f.reopen()
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant", knownNotice: notice))
    }

    @Test("No-notice physical dispatch allows only the exact current assistant, not an added task")
    func physicalDispatchNoNotice() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let stamp = try f.stamp()
        try f.save(.init(id: "current-user", role: .user, content: "continue", isFinished: false),
                   session: f.owner.sessionID)
        let tail = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: stamp)
        try f.save(.init(id: "new-assistant", role: .assistant, content: "", isFinished: false), session: f.owner.sessionID)
        #expect(f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant"))
        try f.save(.init(id: "newer-user", role: .user, content: "Newer task", isFinished: false), session: f.owner.sessionID)
        #expect(!f.database.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "new-assistant"))
    }

    @Test("Foreign registered project, mismatched directory and stale database generation fail closed")
    func ownerDirectoryAndGeneration() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let priorStamp = try f.stamp()
        let priorTail = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: priorStamp)
        #expect(await f.bridge.isProjectContinuationTailCurrent(priorTail))
        let wrongProject = OrdinaryStoredHistoryOwner(sessionID: f.owner.sessionID,
            storedProjectID: f.foreignOwner.storedProjectID, storedDirectory: f.owner.storedDirectory)
        let wrongDirectory = OrdinaryStoredHistoryOwner(sessionID: f.owner.sessionID,
            storedProjectID: f.owner.storedProjectID, storedDirectory: f.owner.storedDirectory + "/.")
        let wrongSession = OrdinaryStoredHistoryOwner(sessionID: f.foreignOwner.sessionID,
            storedProjectID: f.owner.storedProjectID, storedDirectory: f.owner.storedDirectory)
        for foreign in [wrongProject, wrongDirectory, wrongSession] {
            do {
                _ = try await f.bridge.prepareProjectContinuationTail(owner: foreign, expectedStorage: priorStamp)
                Issue.record("Mismatched persisted owner was accepted")
            } catch {
                // A wrong owner must be an explicit failed storage read, not
                // a fallback to the currently selected project or resident feed.
            }
        }
        f.reopen()
        let freshStamp = try f.stamp()
        #expect(freshStamp != priorStamp)
        #expect(!(await f.bridge.isProjectContinuationTailCurrent(priorTail)))
        do {
            _ = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: priorStamp)
            Issue.record("Previous connection generation was accepted after reopen")
        } catch {
            // The same file reopened is not the same prepared connection.
        }
        let fresh = try await f.bridge.prepareProjectContinuationTail(owner: f.owner, expectedStorage: freshStamp)
        #expect(!selected(fresh.rows).isEmpty)
        #expect(await f.bridge.isProjectContinuationTailCurrent(fresh))
    }
}
