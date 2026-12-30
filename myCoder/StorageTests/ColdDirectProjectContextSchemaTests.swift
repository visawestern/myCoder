import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Cold project context does not invalidate the admitted SQLite scope")
struct ColdDirectProjectContextSchemaTests {
    @Test("Cold file-backed namespace is created before capture; first reads and mining do not perform DDL")
    func firstContextOnColdFile() throws {
        let scratch = try TestDatabaseScratch.directory("cold-direct-context")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let file = scratch.appendingPathComponent("context.sqlite")
        let db = DatabaseManager(preparingAt: file)
        defer { db.disconnectForReset() }
        let observer = try Connection(file.path, readonly: true)
        let root = scratch.appendingPathComponent("Project").path
        let session = "cold-chat"
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: session, projectId: root, title: "Cold", directory: root)
        let generation = try #require(db.startupReadReceipt)
        let old = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root, expectedGeneration: generation)
        let memory = ProjectTableNamespace.tableName(projectID: root, base: "memory_chunks")
        #expect(try observer.scalar("SELECT 1 FROM sqlite_master WHERE name = ?", memory) == nil)

        let prepared = try db.prepareDirectProjectMemory(before: old)
        #expect(prepared.owner == old.owner)
        #expect(prepared.storage.generation == old.storage.generation)
        #expect(prepared.storage.schemaVersion > old.storage.schemaVersion)
        let final = try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: root, expectedGeneration: generation)
        #expect(final.storage == prepared.storage)
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == final.storage.schemaVersion)

        try db.requirePreparedDirectProjectMemory(final)
        #expect(ProjectFileIndexStore.loadExisting(projectPath: root, database: db).isEmpty)
        #expect(try db.existingDirectContextCodeIndex(final) == nil)
        let rows = [ProjectMemoryExtraction.SourceMessage(id: "synthetic-user", role: "user",
            text: "Always keep the display ordering stable.", isFinished: true)]
        let mined = try db.collectPreparedDirectProjectMemory(rows, scope: final)
        #expect(mined.1 == 1 && mined.0.map(\.text) == ["Always keep the display ordering stable."])
        #expect(try db.collectPreparedDirectProjectMemory(rows, scope: final).1 == 0)
        #expect(try db.prepareDirectProjectMemory(before: final).storage == final.storage)
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == final.storage.schemaVersion)
        #expect(try observer.scalar("SELECT 1 FROM sqlite_master WHERE name = ?",
                                   ProjectFileIndexStore.tableName(projectPath: root)) == nil)
        #expect(try observer.scalar("SELECT 1 FROM sqlite_master WHERE name = ?",
                                   ProjectTableNamespace.tableName(projectID: root, base: "code_symbols")) == nil)
    }

    @Test("Foreign scope and stale schema cannot create memory by borrowing a real chat")
    func refusesForeignScopeAndStaleCookie() throws {
        let scratch = try TestDatabaseScratch.directory("cold-direct-context-denial")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let db = DatabaseManager(preparingAt: scratch.appendingPathComponent("context.sqlite"))
        defer { db.disconnectForReset() }
        let root = scratch.appendingPathComponent("Project").path
        let foreign = scratch.appendingPathComponent("Other").path
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertProject(id: foreign, name: "Foreign", path: foreign)
        try db.insertSession(id: "cold-chat", projectId: root, title: "Cold", directory: root)
        let generation = try #require(db.startupReadReceipt)
        let real = try db.readOrdinaryHistoryScope(sessionID: "cold-chat", expectedDirectory: root,
                                                   expectedGeneration: generation)
        let wrong = OrdinaryStoredHistoryScope(owner: .init(sessionID: "cold-chat", storedProjectID: foreign,
                                                           storedDirectory: foreign), storage: real.storage)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try db.prepareDirectProjectMemory(before: wrong)
        }
        let connection = try #require(db.db)
        let foreignMemory = ProjectTableNamespace.tableName(projectID: foreign, base: "memory_chunks")
        #expect(try connection.scalar("SELECT 1 FROM sqlite_master WHERE name = ?", foreignMemory) == nil)
        #expect(db.localCommandStorageStamp(expectedGeneration: generation) == real.storage)

        _ = try db.prepareDirectProjectMemory(before: real)
        #expect(throws: OrdinaryStoredHistoryReadError.storageChanged) {
            try db.requirePreparedDirectProjectMemory(real)
        }
    }
}
