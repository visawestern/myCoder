import Foundation
import Testing
@testable import myCoder

/// Edge-ветви AttachmentImportExecutor (nil store) и
/// ProjectDatabaseManager+Maintenance (countMessages/countUserMessages) на in-memory БД.
@Suite("Attachment/maintenance — edge-ветви")
struct AttachmentMaintenanceEdgeTests {

    @Test("importResult: nil store — no-op без краша")
    func importResultNilStore() {
        let result = ClipboardPasteResult(images: [], files: [])
        AttachmentImportExecutor.importResult(result, into: nil)
    }

    @Test("countMessages/countUserMessages: пустая БД → 0")
    func countsEmpty() throws {
        let db = try ProjectDatabaseManager.createInMemory(projectPath: "/tmp/maint-counts-\(UUID().uuidString)")
        #expect(try db.countMessages(sessionId: "s1") == 0)
        #expect(try db.countUserMessages(sessionId: "s1") == 0)
        #expect(try db.sessionCount() == 0)
        #expect(try db.messageCount() == 0)
    }

    @Test("countMessages/countUserMessages: после вставки")
    func countsAfterInsert() throws {
        let path = "/tmp/maint-counts2-\(UUID().uuidString)"
        let db = try ProjectDatabaseManager.createInMemory(projectPath: path)
        try db.insertSession(id: "s1", title: "T", directory: path)
        try db.insertMessage(id: "m1", sessionId: "s1", role: "user", content: "q", isFinished: true)
        try db.insertMessage(id: "m2", sessionId: "s1", role: "assistant", content: "a", isFinished: true)
        #expect(try db.countMessages(sessionId: "s1") == 2)
        #expect(try db.countUserMessages(sessionId: "s1") == 1)
    }
}
