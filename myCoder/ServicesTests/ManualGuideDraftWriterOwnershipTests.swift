import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage

@Suite("Manual guide draft queued physical ownership", .timeLimit(.minutes(1)))
struct ManualGuideDraftWriterOwnershipTests {
    @Test("Queued Add cannot overwrite the replacement or hydrate it after same-handle reset")
    func sameIDAfterReset() throws {
        let fixture = try Fixture()
        let owner = try fixture.owner()
        let snapshot = ChatDraftWriter.Snapshot(text: "Original with guide", attachmentsJSON: "Original attachments")
        try fixture.whileWritesPaused {
            #expect(fixture.writer.saveManualGuide(sessionID: fixture.id, snapshot: snapshot, owner: owner))
            // Duplicate native onChange must not create an unowned second write.
            fixture.writer.save(sessionID: fixture.id, snapshot: snapshot)
            let detachedOldRead = try #require(fixture.writer.load(sessionID: fixture.id))
            #expect(detachedOldRead == snapshot)
            try fixture.db.reset()
            try fixture.createChat(text: "Replacement", attachments: "New attachments")
            let current = try #require(fixture.db.startupReadReceipt)
            #expect(current != owner.storage.generation)
            #expect(fixture.db.localCommandStorageStamp(expectedGeneration: owner.storage.generation) == nil)
            #expect(fixture.db.localCommandStorageStamp(expectedGeneration: current) != owner.storage)
            let replacement = fixture.writer.load(sessionID: fixture.id)
            #expect(replacement?.text == "Replacement" && replacement?.attachmentsJSON == "New attachments")
            #expect(fixture.writer.snapshotToRestore(sessionID: fixture.id, loaded: replacement) == replacement)
            #expect(fixture.writer.snapshotToRestore(sessionID: fixture.id, loaded: detachedOldRead) == replacement)
        }
        fixture.waitForWrites()
        fixture.writer.retryFailedWrite(sessionID: fixture.id)
        fixture.waitForWrites()
        #expect(try fixture.db.getSessionDraft(sessionId: fixture.id).text == "Replacement")
        #expect(try fixture.db.getSessionDraft(sessionId: fixture.id).attachmentsJSON == "New attachments")
        #expect(!fixture.writer.hasFailedWrite(sessionID: fixture.id))
    }

    @Test("Same tuple deletion/reinsertion revokes the old physical Add before its queued write")
    func replacedRowWithoutSchemaChange() throws {
        let fixture = try Fixture()
        let owner = try fixture.owner()
        let snapshot = ChatDraftWriter.Snapshot(text: "Old guide", attachmentsJSON: "Old attachment")
        try fixture.whileWritesPaused {
            #expect(fixture.writer.saveManualGuide(sessionID: fixture.id, snapshot: snapshot, owner: owner))
            #expect(try fixture.db.deleteSession(id: fixture.id))
            try fixture.createChat(text: "Replacement", attachments: "Replacement data")
            #expect(fixture.db.localCommandStorageStamp(expectedGeneration: owner.storage.generation) == owner.storage)
        }
        fixture.waitForWrites()
        #expect(try fixture.db.getSessionDraft(sessionId: fixture.id).text == "Replacement")
        #expect(try fixture.db.getSessionDraft(sessionId: fixture.id).attachmentsJSON == "Replacement data")
        fixture.writer.retryFailedWrite(sessionID: fixture.id)
        fixture.waitForWrites()
        #expect(try fixture.db.getSessionDraft(sessionId: fixture.id).text == "Replacement")
        #expect(fixture.writer.load(sessionID: fixture.id)?.text == "Replacement")
    }

    @Test("Current owner commits both fields once and cached Add cannot escape into reset chat")
    func currentOwnerThenReset() throws {
        let fixture = try Fixture()
        let owner = try fixture.owner()
        let snapshot = ChatDraftWriter.Snapshot(text: "Current guide", attachmentsJSON: "Original attachments")
        fixture.whileWritesPaused {
            #expect(fixture.writer.saveManualGuide(sessionID: fixture.id, snapshot: snapshot, owner: owner))
            fixture.writer.save(sessionID: fixture.id, snapshot: snapshot)
        }
        fixture.waitForWrites()
        #expect(try fixture.db.getSessionDraft(sessionId: fixture.id).text == snapshot.text)
        #expect(try fixture.db.getSessionDraft(sessionId: fixture.id).attachmentsJSON == snapshot.attachmentsJSON)
        #expect(!fixture.writer.hasFailedWrite(sessionID: fixture.id))
        #expect(try !fixture.db.isManualGuideChatPreviewCurrent(owner))
        try fixture.db.reset()
        try fixture.createChat(text: "Fresh draft", attachments: nil)
        #expect(fixture.writer.snapshotToRestore(sessionID: fixture.id, loaded: snapshot) == nil)
        #expect(fixture.writer.load(sessionID: fixture.id)?.text == "Fresh draft")
    }

    @Test("Wrong chat or manager cannot admit, cache, or persist a protected Add")
    func wrongOwnerAdmission() throws {
        let fixture = try Fixture()
        let foreign = try Fixture()
        let owner = try fixture.owner()
        let snapshot = ChatDraftWriter.Snapshot(text: "Private guide", attachmentsJSON: "Private attachments")
        let wrongID = "foreign-chat"
        let key = ChatSession.standaloneProjectKey
        try fixture.db.insertSession(id: wrongID, projectId: key, title: "Foreign", directory: key)
        let currentOwner = try fixture.owner()
        #expect(!fixture.writer.saveManualGuide(sessionID: wrongID, snapshot: snapshot, owner: currentOwner))
        #expect(!foreign.writer.saveManualGuide(sessionID: fixture.id, snapshot: snapshot, owner: owner))
        fixture.waitForWrites()
        foreign.waitForWrites()
        #expect(fixture.writer.load(sessionID: wrongID)?.text == nil)
        #expect(foreign.writer.load(sessionID: foreign.id)?.text == "Original")
    }

    @Test("Loading a committed protected guide never strips its exact witness before same-ID replacement")
    func committedLoadThenReplacement() throws {
        let fixture = try Fixture()
        let snapshot = ChatDraftWriter.Snapshot(text: "Committed guide", attachmentsJSON: "Old attachment")
        #expect(fixture.writer.saveManualGuide(sessionID: fixture.id, snapshot: snapshot, owner: try fixture.owner()))
        fixture.waitForWrites()
        let loaded = try #require(fixture.writer.load(sessionID: fixture.id))
        #expect(loaded == snapshot)
        #expect(fixture.writer.snapshotToRestore(sessionID: fixture.id, loaded: loaded) == snapshot)
        let deleted = try fixture.db.deleteSession(id: fixture.id)
        try #require(deleted)
        try fixture.createChat(text: "Replacement", attachments: "New attachment")
        #expect(fixture.writer.snapshotToRestore(sessionID: fixture.id, loaded: loaded) == nil)
        let fresh = try #require(fixture.writer.load(sessionID: fixture.id))
        #expect(fresh == .init(text: "Replacement", attachmentsJSON: "New attachment"))
        #expect(fixture.writer.snapshotToRestore(sessionID: fixture.id, loaded: loaded) == fresh)
    }

    @MainActor
    @Test("API replacement refuses uncommitted protected attachment inheritance even while writer is paused")
    func apiCannotQueueBehindUncommittedAdd() async throws {
        let fixture = try Fixture()
        let writer = fixture.writer, id = fixture.id
        let owner = try fixture.owner()
        let snapshot = ChatDraftWriter.Snapshot(text: "Old protected draft", attachmentsJSON: "Old attachment")
        fixture.queue.suspend()
        var resumed = false
        defer { if !resumed { fixture.queue.resume() } }
        #expect(writer.saveManualGuide(sessionID: id, snapshot: snapshot, owner: owner))
        var finished = false
        let operation = Task { @MainActor in
            defer { finished = true }
            return try await writer.replaceText(sessionID: id, text: "API replacement")
        }
        // On the old code the unscoped replacement becomes visible as pending
        // while the queue is suspended. Never await its blocked write here.
        for _ in 0..<100 {
            if finished || writer.load(sessionID: id)?.text == "API replacement" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(finished)
        #expect(writer.load(sessionID: id) == snapshot)
        let deleted = try fixture.db.deleteSession(id: id)
        try #require(deleted)
        try fixture.createChat(text: "Replacement", attachments: "New attachment")
        fixture.queue.resume()
        resumed = true
        await #expect(throws: (any Error).self) { try await operation.value }
        fixture.waitForWrites()
        let disk = try fixture.db.getSessionDraft(sessionId: id)
        #expect(disk.text == "Replacement" && disk.attachmentsJSON == "New attachment")
    }

    @MainActor
    @Test("API edit derived from a committed protected draft retains its exact receipt across the queued write")
    func apiCommittedSourceCannotCrossReplacement() async throws {
        let fixture = try Fixture()
        let writer = fixture.writer, id = fixture.id
        let snapshot = ChatDraftWriter.Snapshot(text: "Original guide", attachmentsJSON: "Old attachment")
        #expect(writer.saveManualGuide(sessionID: id, snapshot: snapshot, owner: try fixture.owner()))
        fixture.waitForWrites()
        #expect(writer.load(sessionID: id) == snapshot)
        // Positive committed edit really preserves the attachments, and must
        // retain the refreshed receipt rather than permanently lock the draft.
        let committed = try await writer.replaceText(sessionID: id, text: "Current legitimate edit")
        #expect(committed.text == "Current legitimate edit" && committed.attachmentsJSON == "Old attachment")
        #expect(writer.load(sessionID: id) == committed)
        fixture.queue.suspend()
        var resumed = false
        defer { if !resumed { fixture.queue.resume() } }
        let operation = Task { @MainActor in try await writer.replaceText(sessionID: id, text: "Stale API edit") }
        for _ in 0..<100 {
            if writer.load(sessionID: id)?.text == "Stale API edit" { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(writer.load(sessionID: id)?.text == "Stale API edit")
        let deleted = try fixture.db.deleteSession(id: id)
        try #require(deleted)
        try fixture.createChat(text: "Replacement", attachments: "New attachment")
        fixture.queue.resume()
        resumed = true
        await #expect(throws: (any Error).self) { try await operation.value }
        fixture.waitForWrites()
        let disk = try fixture.db.getSessionDraft(sessionId: id)
        #expect(disk.text == "Replacement" && disk.attachmentsJSON == "New attachment")
    }

    @Test("Canonically equal but byte-distinct text and attachment changes are persisted as distinct edits")
    func exactDraftBytes() throws {
        let fixture = try Fixture()
        let a = ChatDraftWriter.Snapshot(text: "e\u{0301}", attachmentsJSON: "{\"name\":\"e\u{0301}\"}")
        let b = ChatDraftWriter.Snapshot(text: "é", attachmentsJSON: a.attachmentsJSON)
        let c = ChatDraftWriter.Snapshot(text: b.text, attachmentsJSON: "{\"name\":\"é\"}")
        #expect(a.text == b.text && b.attachmentsJSON == c.attachmentsJSON)
        #expect(a != b && b != c)
        for value in [a, b, c] {
            fixture.writer.save(sessionID: fixture.id, snapshot: value)
            fixture.waitForWrites()
            let stored = try fixture.db.getSessionDraft(sessionId: fixture.id)
            #expect(stored.text.map { Data($0.utf8) } == value.text.map { Data($0.utf8) })
            #expect(stored.attachmentsJSON.map { Data($0.utf8) } == value.attachmentsJSON.map { Data($0.utf8) })
        }
    }

    private final class Fixture {
        let id = "synthetic-manual-guide-chat"
        let db = DatabaseManager.createInMemory()
        let queue = DispatchQueue(label: "synthetic.manual-guide-owned-draft")
        let writer: ChatDraftWriter
        init() throws {
            writer = ChatDraftWriter(database: db, queue: queue)
            try createChat(text: "Original", attachments: "Original attachments")
        }
        func createChat(text: String, attachments: String?) throws {
            let key = ChatSession.standaloneProjectKey
            try db.insertSession(id: id, projectId: key, title: "Synthetic", directory: key)
            try db.setSessionDraft(sessionId: id, text: text, attachmentsJSON: attachments)
        }
        func whileWritesPaused(_ body: () throws -> Void) rethrows {
            queue.suspend()
            defer { queue.resume() }
            try body()
        }
        func waitForWrites() { queue.sync {} }
        func owner() throws -> ManualGuideChatPreviewReceipt {
            let generation = try #require(db.startupReadReceipt)
            let storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
            let scope = try #require(ManualGuideChatPreviewScope(sessionID: id,
                projectID: nil, projectRoot: nil, sessionDirectory: ChatSession.standaloneProjectKey))
            let receipt = try db.captureManualGuideChatPreview(scope: scope, expectedStorage: storage)
            return try #require(receipt)
        }
    }
}
