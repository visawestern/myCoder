import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage

@Suite("Composer draft persistence", .timeLimit(.minutes(1)))
struct ChatDraftWriterPersistenceTests {
    @Test("session.draft keeps pending attachments and acknowledges only SQLite commits")
    func actionEditUsesLatestAttachmentsAndReportsRefusal() async throws {
        let fixture = try Fixture()
        let db = fixture.database
        let writer = fixture.writer
        try db.exec("""
            CREATE TRIGGER refuse_action BEFORE UPDATE OF draft_text ON sessions
            BEGIN SELECT RAISE(ABORT, 'refused draft'); END
            """)
        writer.save(sessionID: "tested", snapshot: .init(text: "typed", attachmentsJSON: "new attachments"))
        fixture.waitForWrites()
        #expect(writer.hasFailedWrite(sessionID: "tested"))
        await #expect(throws: (any Error).self) {
            try await writer.replaceText(sessionID: "tested", text: "blocked")
        }
        #expect(try db.getSessionDraft(sessionId: "tested").text == nil)
        #expect(writer.load(sessionID: "tested")?.text == "typed")
        try db.exec("DROP TRIGGER refuse_action")
        let committed = try await writer.replaceText(sessionID: "tested", text: "action text")
        #expect(committed.text == "action text")
        #expect(committed.attachmentsJSON == "new attachments")
        #expect(!writer.hasFailedWrite(sessionID: "tested"))
        writer.retryFailedWrite(sessionID: "tested")
        fixture.waitForWrites()
        let durable = try db.getSessionDraft(sessionId: "tested")
        #expect(durable.text == committed.text)
        #expect(durable.attachmentsJSON == committed.attachmentsJSON)
        await #expect(throws: (any Error).self) {
            try await writer.replaceText(sessionID: "missing", text: "must fail")
        }
        #expect(writer.load(sessionID: "missing")?.text == nil)
    }

    @Test("Reopening keeps a refused edit, and a later identical save actually writes it")
    func refusedEditCanBeSavedAgain() throws {
        let fixture = try Fixture()
        let db = fixture.database
        let writer = fixture.writer
        let file = FileInfo(name: "synthetic-note.txt", type: .unknown)
        let snapshot = ChatDraftWriter.makeSnapshot(text: "recent edit", images: [], files: [file])
        try db.setSessionDraft(sessionId: "tested", text: "prior draft", attachmentsJSON: "prior attachment data")
        try db.setSessionDraft(sessionId: "control", text: "other chat", attachmentsJSON: nil)
        try db.exec("""
            CREATE TRIGGER refuse_draft BEFORE UPDATE OF draft_text, draft_attachments ON sessions
            WHEN OLD.id = 'tested'
            BEGIN SELECT RAISE(ABORT, 'synthetic draft write refusal'); END
            """)
        writer.save(sessionID: "tested", text: "recent edit", images: [], files: [file])
        fixture.waitForWrites()

        let prior = try db.getSessionDraft(sessionId: "tested")
        #expect(prior.text == "prior draft")
        #expect(prior.attachmentsJSON == "prior attachment data")
        #expect(writer.hasFailedWrite(sessionID: "tested"))
        let reopened = writer.snapshotToRestore(sessionID: "tested", loaded: writer.load(sessionID: "tested"))
        #expect(reopened?.text == snapshot.text)
        #expect(reopened?.attachmentsJSON == snapshot.attachmentsJSON)
        #expect(writer.load(sessionID: "control")?.text == "other chat")

        try db.exec("DROP TRIGGER refuse_draft")
        #expect(try db.getSessionDraft(sessionId: "tested").text == "prior draft")
        writer.save(sessionID: "tested", text: "recent edit", images: [], files: [file])
        fixture.waitForWrites()
        #expect(!writer.hasFailedWrite(sessionID: "tested"))
        let saved = try db.getSessionDraft(sessionId: "tested")
        #expect(saved.text == snapshot.text)
        #expect(saved.attachmentsJSON == snapshot.attachmentsJSON)
        #expect(try db.getSessionDraft(sessionId: "control").text == "other chat")
    }

    @Test("An early save never inserts a ghost and can write unchanged once the session exists")
    func zeroRowWriteIsNotACommit() throws {
        let fixture = try Fixture()
        fixture.writer.save(sessionID: "not-yet-created", text: "typed early", images: [], files: [])
        fixture.waitForWrites()
        #expect(try fixture.database.getAllSessionsAcrossProjects().map(\.id).sorted() == ["control", "tested"])
        #expect(fixture.writer.load(sessionID: "not-yet-created")?.text == "typed early")
        #expect(fixture.writer.hasFailedWrite(sessionID: "not-yet-created"))

        try fixture.database.insertSession(id: "not-yet-created", projectId: "synthetic", title: "Synthetic",
                                           directory: fixture.directory.path)
        fixture.writer.retryFailedWrite(sessionID: "not-yet-created")
        fixture.waitForWrites()
        #expect(!fixture.writer.hasFailedWrite(sessionID: "not-yet-created"))
        #expect(try fixture.database.getSessionDraft(sessionId: "not-yet-created").text == "typed early")
    }

    @Test("SQLite busy retains the last committed data, logs without contents and retries only locally")
    func busyWriteKeepsPriorDraftAndEmitsSafeWarning() throws {
        let fixture = try Fixture()
        let db = fixture.database
        let writer = fixture.writer
        try db.setSessionDraft(sessionId: "tested", text: "already saved", attachmentsJSON: nil)
        let connection = try Connection(fixture.directory.appendingPathComponent("draft-fixture.sqlite").path)
        let logs = Mutex<[String]>([])
        try connection.execute("BEGIN IMMEDIATE")
        AppLog.$failureSink.withValue({ text in logs.withLock { $0.append(text) } }) {
            writer.save(sessionID: "tested", text: "private synthetic input", images: [], files: [])
            fixture.waitForWrites()
        }
        try connection.execute("ROLLBACK")

        #expect(writer.hasFailedWrite(sessionID: "tested"))
        #expect(writer.load(sessionID: "tested")?.text == "private synthetic input")
        #expect(try db.getSessionDraft(sessionId: "tested").text == "already saved")
        #expect(logs.withLock { $0.count } == 1)
        #expect(logs.withLock { $0.first?.contains("Write composer draft") } == true)
        #expect(logs.withLock { $0.first?.contains("private synthetic input") } == false)

        writer.retryFailedWrite(sessionID: "control")
        fixture.waitForWrites()
        #expect(try db.getSessionDraft(sessionId: "tested").text == "already saved")
        writer.retryFailedWrite(sessionID: "tested")
        fixture.waitForWrites()
        #expect(!writer.hasFailedWrite(sessionID: "tested"))
        #expect(try db.getSessionDraft(sessionId: "tested").text == "private synthetic input")
    }

    @Test("Queued newer edits and failed clearing do not resurrect an older draft")
    func outstandingDraftWinsWhileQueueIsBusy() throws {
        let fixture = try Fixture()
        let db = fixture.database
        let writer = fixture.writer
        try db.setSessionDraft(sessionId: "tested", text: "stored", attachmentsJSON: nil)
        let beforeTyping = writer.load(sessionID: "tested")
        fixture.whileWritesPaused {
            writer.save(sessionID: "tested", text: "older in queue", images: [], files: [])
            writer.save(sessionID: "tested", text: "latest in queue", images: [], files: [])
            #expect(writer.snapshotToRestore(sessionID: "tested", loaded: beforeTyping)?.text == "latest in queue")
        }
        fixture.waitForWrites()
        #expect(try db.getSessionDraft(sessionId: "tested").text == "latest in queue")

        try db.exec("""
            CREATE TRIGGER refuse_clear BEFORE UPDATE OF draft_text ON sessions
            WHEN OLD.id = 'tested' AND NEW.draft_text IS NULL
            BEGIN SELECT RAISE(ABORT, 'synthetic clear refusal'); END
            """)
        writer.clear(sessionID: "tested")
        fixture.waitForWrites()
        #expect(writer.hasFailedWrite(sessionID: "tested"))
        #expect(writer.load(sessionID: "tested") == ChatDraftWriter.Snapshot())
        #expect(try db.getSessionDraft(sessionId: "tested").text == "latest in queue")
        try db.exec("DROP TRIGGER refuse_clear")
        writer.retryFailedWrite(sessionID: "tested")
        fixture.waitForWrites()
        #expect(!writer.hasFailedWrite(sessionID: "tested"))
        #expect(try db.getSessionDraft(sessionId: "tested").text == nil)
    }

    @Test("Queued saves survive the end of the caller's log scope")
    func rapidSavesAcrossScopes() throws {
        let fixture = try Fixture()
        let logs = Mutex<[String]>([])
        fixture.whileWritesPaused {
            for number in 0..<100 {
                fixture.writer.save(sessionID: "tested", text: "draft-\(number)", images: [], files: [])
            }
            AppLog.$failureSink.withValue({ line in logs.withLock { $0.append(line) } }) {
                fixture.writer.save(sessionID: "missing", text: "sensitive", images: [], files: [])
            }
            fixture.writer.save(sessionID: "control", text: "separate", images: [], files: [])
        }
        fixture.waitForWrites()
        #expect(try fixture.database.getSessionDraft(sessionId: "tested").text == "draft-99")
        #expect(try fixture.database.getSessionDraft(sessionId: "control").text == "separate")
        #expect(logs.withLock { $0.count == 1 && !$0[0].contains("sensitive") })
    }

    private enum ComposerResetRace: CaseIterable, Sendable {
        case sameHandleABA, failedResetReenabled
    }

    @Test("Paused committed composer clear cannot cross a reset even when the same handle and all physical owner bytes recur",
          arguments: ComposerResetRace.allCases)
    private func committedComposerResetGeneration(scenario: ComposerResetRace) throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let connection = try #require(db.db)
        let root = "/synthetic/composer-reset"
        let sessionID = "synthetic-reset-composer-session"
        let stableID = "0D7614DC-4539-431F-97A4-306B4E859A5E"
        let snapshot = ChatDraftWriter.Snapshot(text: "Exact repeated authored draft",
            attachmentsJSON: "Exact repeated attachment bytes")
        try seedComposerResetOwner(db: db, connection: connection, root: root, sessionID: sessionID,
            stableID: stableID, snapshot: snapshot)
        let generation = try #require(db.startupReadReceipt)
        let scope = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root,
            expectedGeneration: generation)
        let owner = try db.captureComposerLaunchStorage(scope: scope, workspaceRoot: root,
            expectedGeneration: generation)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        _ = try bridge.commitNewQueuedHuman(Message(role: .user, content: "Original committed human"),
            scope: scope, composerOwner: owner)
        let queue = DispatchQueue(label: "synthetic.composer.reset-generation")
        let writer = ChatDraftWriter(database: db, queue: queue)
        #expect(writer.load(sessionID: sessionID) == snapshot)
        queue.suspend()
        var resumed = false
        defer { if !resumed { queue.resume() } }
        writer.replaceCommittedComposerDraft(sessionID: sessionID, owner: owner,
            expected: [snapshot], replacement: .init())
        switch scenario {
        case .sameHandleABA:
            try db.reset()
            try seedComposerResetOwner(db: db, connection: connection, root: root, sessionID: sessionID,
                stableID: stableID, snapshot: snapshot)
            let replacementGeneration = try #require(db.startupReadReceipt)
            #expect(replacementGeneration != generation)
            let replacementScope = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root,
                expectedGeneration: replacementGeneration)
            #expect(replacementScope.owner == scope.owner)
            #expect(try db.getMessagesBySession(sessionId: sessionID).isEmpty)
        case .failedResetReenabled:
            // Failure before the first DROP must still retire the old generation.
            // Re-enable SQL writes before draining so query_only cannot mask a bug.
            try connection.execute("PRAGMA query_only=ON")
            #expect(throws: (any Error).self) { try db.reset() }
            try connection.execute("PRAGMA query_only=OFF")
            #expect(db.startupReadReceipt == nil)
            #expect(try db.getMessagesBySession(sessionId: sessionID).count == 1)
        }
        #expect(db.db === connection)
        #expect(throws: (any Error).self) { try db.isComposerLaunchStorageCurrent(owner) }
        queue.resume()
        resumed = true
        queue.sync {}
        let retained = try db.getSessionDraft(sessionId: sessionID)
        #expect(retained.text == snapshot.text && retained.attachmentsJSON == snapshot.attachmentsJSON)
        #expect(writer.load(sessionID: sessionID) == snapshot)
        #expect(!writer.hasFailedWrite(sessionID: sessionID), "No ownerless retry is installed for a denied cleanup")

        // A verified fresh reset/owner must clear successfully; this is not a
        // blanket prohibition or a permanently broken writer after reset.
        if scenario == .failedResetReenabled {
            try db.reset()
            try seedComposerResetOwner(db: db, connection: connection, root: root, sessionID: sessionID,
                stableID: stableID, snapshot: snapshot)
        }
        let freshGeneration = try #require(db.startupReadReceipt)
        let freshScope = try db.readOrdinaryHistoryScope(sessionID: sessionID, expectedDirectory: root,
            expectedGeneration: freshGeneration)
        let fresh = try db.captureComposerLaunchStorage(scope: freshScope, workspaceRoot: root,
            expectedGeneration: freshGeneration)
        try #require(try db.isComposerLaunchStorageCurrent(fresh))
        #expect(freshGeneration != generation && fresh != owner)
        _ = try bridge.commitNewQueuedHuman(Message(role: .user, content: "Fresh committed human"),
            scope: freshScope, composerOwner: fresh)
        writer.replaceCommittedComposerDraft(sessionID: sessionID, owner: fresh,
            expected: [snapshot], replacement: .init())
        queue.sync {}
        let cleared = try db.getSessionDraft(sessionId: sessionID)
        #expect(cleared.text == nil && cleared.attachmentsJSON == nil)
        #expect(try db.getMessagesBySession(sessionId: sessionID).map(\.content) == ["Fresh committed human"])
    }

    /// - Input: exact isolated in-memory manager, same physical fixture IDs and saved draft.
    /// - Output: recreated owner with deterministic rowids, creation stamps and byte-identical stored identity.
    /// - What: isolate generation as the single differing Composer witness value after reset.
    /// - Dependencies: actual registered project/session inserts and the caller's synthetic connection.
    private func seedComposerResetOwner(db: DatabaseManager, connection: Connection, root: String,
        sessionID: String, stableID: String, snapshot: ChatDraftWriter.Snapshot) throws {
        try db.insertProject(id: root, name: "Synthetic reset project", path: root, stableId: stableID)
        try db.insertSession(id: sessionID, projectId: root, title: "Synthetic reset chat", directory: root)
        try connection.run("UPDATE main.projects SET rowid=41,created_at=101 WHERE id=? COLLATE BINARY", root)
        try connection.run("UPDATE main.sessions SET rowid=42,created_at=102 WHERE id=? COLLATE BINARY", sessionID)
        try #require(try connection.scalar("""
            SELECT COUNT(*) FROM main.projects WHERE rowid=41 AND created_at=101 AND id=? COLLATE BINARY
            AND path=? COLLATE BINARY AND stable_id=? COLLATE BINARY AND archived_at IS NULL
            """, root, root, stableID) as? Int64 == 1)
        try #require(try connection.scalar("""
            SELECT COUNT(*) FROM main.sessions WHERE rowid=42 AND created_at=102 AND id=? COLLATE BINARY
            AND project_id=? COLLATE BINARY AND directory=? COLLATE BINARY AND is_archived=0
            """, sessionID, root, root) as? Int64 == 1)
        try #require(try db.setSessionDraft(sessionId: sessionID, text: snapshot.text,
            attachmentsJSON: snapshot.attachmentsJSON))
    }

    private final class Fixture {
        let directory: URL
        let database: DatabaseManager
        let writer: ChatDraftWriter
        private let queue = DispatchQueue(label: "test.synthetic-composer.drafts")

        init() throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("draft-retry-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            let db = DatabaseManager.createInMemory()
            let file = try Connection(directory.appendingPathComponent("draft-fixture.sqlite").path)
            file.busyTimeout = 0
            let backup = try #require(db.db).backup(usingConnection: file)
            try backup.step()
            backup.finish()
            db.db = file
            for id in ["tested", "control"] {
                try db.insertSession(id: id, projectId: "synthetic", title: id, directory: directory.path)
            }
            database = db
            writer = ChatDraftWriter(database: db, queue: queue)
        }

        deinit {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("Could not remove draft test fixture: \(error)") }
        }

        func waitForWrites() { queue.sync {} }

        func whileWritesPaused(_ body: () -> Void) {
            queue.suspend()
            defer { queue.resume() }
            body()
        }
    }
}
