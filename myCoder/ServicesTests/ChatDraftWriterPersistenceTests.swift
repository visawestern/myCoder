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
