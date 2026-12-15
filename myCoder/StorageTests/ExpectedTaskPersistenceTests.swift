import Foundation
import Testing
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage

/// Expected tasks survive relaunches, never duplicate, are marked
/// interrupted after a crash, and die with their chat.
@Suite("ExpectedTask persistence")
struct ExpectedTaskPersistenceTests {

    private func makeDatabase() -> DatabaseManager {
        DatabaseManager(inMemory: true)
    }

    private func seedSession(_ db: DatabaseManager, id: String = "s1") throws {
        try db.insertProject(id: "p1", name: "P", path: "/tmp/p1")
        try db.insertSession(id: id, projectId: "p1", title: "Chat", directory: "/tmp/p1")
    }

    private func task(sessionID: String = "s1",
                      status: ExpectedTask.Status = .pending) -> ExpectedTask {
        ExpectedTask(
            sessionID: sessionID,
            text: "Исправь парсер.swift",
            files: [FileInfo(name: "a.swift", type: .swift, path: "/tmp/a.swift")],
            images: [ClipboardImage(base64: "aGk=", mimeType: "image/png")],
            status: status,
            disposition: .deferToCheckpoint,
            reason: "overlap",
            targetFiles: ["/tmp/a.swift", "/tmp/b.swift"],
            conflictFiles: ["/tmp/a.swift"],
            verifyRequired: true
        )
    }

    @Test("insert → load returns every field")
    func roundTrip() throws {
        let db = makeDatabase()
        try seedSession(db)
        let original = task()
        try db.insertExpectedTask(original)

        let loaded = try #require(try db.expectedTasks(sessionId: "s1").first)
        #expect(loaded.id == original.id)
        #expect(loaded.text == original.text)
        #expect(loaded.status == .pending)
        #expect(loaded.disposition == .deferToCheckpoint)
        #expect(loaded.reason == "overlap")
        #expect(loaded.targetFiles == ["/tmp/a.swift", "/tmp/b.swift"])
        #expect(loaded.conflictFiles == ["/tmp/a.swift"])
        #expect(loaded.verifyRequired)
        #expect(loaded.files.first?.name == "a.swift")
        #expect(loaded.files.first?.type == .swift)
        #expect(loaded.files.first?.path == "/tmp/a.swift")
        #expect(loaded.images.first?.base64 == "aGk=")
        #expect(loaded.images.first?.mimeType == "image/png")
    }

    @Test("update writes the new status and finish time")
    func update() throws {
        let db = makeDatabase()
        try seedSession(db)
        var original = task()
        try db.insertExpectedTask(original)

        original.status = .done
        original.finishedAt = Date(timeIntervalSince1970: 1_000)
        try db.updateExpectedTask(original)

        let loaded = try #require(try db.expectedTasks(sessionId: "s1").first)
        #expect(loaded.status == .done)
        #expect(loaded.finishedAt == Date(timeIntervalSince1970: 1_000))
    }

    @Test("delete removes exactly one task")
    func delete() throws {
        let db = makeDatabase()
        try seedSession(db)
        let first = task()
        let second = task()
        try db.insertExpectedTask(first)
        try db.insertExpectedTask(second)

        try db.deleteExpectedTask(id: first.id)
        #expect(try db.expectedTasks(sessionId: "s1").map(\.id) == [second.id])
    }

    @Test("deleting the chat removes its tasks (FKs are off, so explicit)")
    func sessionDeletionCascades() throws {
        let db = makeDatabase()
        try seedSession(db)
        try db.insertExpectedTask(task())

        _ = try db.deleteSession(id: "s1")
        #expect(try db.allExpectedTasks().isEmpty)
    }

    @Test("an app quit marks in-flight tasks interrupted")
    func interruptedOnLoad() throws {
        let db = makeDatabase()
        try seedSession(db)
        try db.insertExpectedTask(task(status: .runningParallel))
        try db.insertExpectedTask(task(status: .verifying))
        try db.insertExpectedTask(task(status: .deferred))

        try db.markInFlightExpectedTasksInterrupted()
        let byStatus = Dictionary(grouping: try db.allExpectedTasks(), by: \.status)
        #expect(byStatus[.interrupted]?.count == 2)
        #expect(byStatus[.deferred]?.count == 1)
    }

    @Test("the same id cannot be inserted twice")
    func noDuplicates() throws {
        let db = makeDatabase()
        try seedSession(db)
        let original = task()
        try db.insertExpectedTask(original)
        #expect(throws: Error.self) {
            try db.insertExpectedTask(original)
        }
        #expect(try db.allExpectedTasks().count == 1)
    }
}
