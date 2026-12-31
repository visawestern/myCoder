import Foundation
import SQLite
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Database startup read receipt")
struct DatabaseStartupReadReceiptTests {
    @Test("Reopen verifies a fresh generation and an injected handle carries no receipt")
    func receiptFollowsItsPreparedConnection() throws {
        let scratch = try TestDatabaseScratch.directory("prepared-database")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let manager = DatabaseManager(preparingAt: scratch.appendingPathComponent("fixture.sqlite"))
        try DatabaseStartupReadVerification.verify(try #require(manager.db), schemaVersion: DatabaseManager.schemaVersion)
        let first = try #require(manager.startupReadReceipt)
        let firstVisit = first.guidanceVisitIdentity
        let reread = try #require(manager.startupReadReceipt)
        #expect(reread == first)
        #expect(reread.guidanceVisitIdentity == firstVisit)
        #expect(firstVisit.uuidString == first.ordinaryWriterEpoch)

        // Publishing even the same handle through the fixture hook is not proof.
        manager.db = manager.db
        #expect(manager.startupReadReceipt == nil)
        manager.disconnectForReset()
        #expect(manager.db == nil)
        #expect(manager.startupReadReceipt == nil)
        manager.reopenAfterReset()
        let second = try #require(manager.startupReadReceipt)
        #expect(second != first)
        #expect(second.guidanceVisitIdentity != firstVisit)
        #expect(second.guidanceVisitIdentity.uuidString == second.ordinaryWriterEpoch)
        #expect(manager.startupReadReceipt?.guidanceVisitIdentity == second.guidanceVisitIdentity)
        #expect(first.guidanceVisitIdentity == firstVisit)
        manager.disconnectForReset()
        #expect(manager.startupReadReceipt == nil)
    }

    @Test("An open file can read messages but cannot attest a partially prepared schema")
    func schemaStepFailureDoesNotAttest() throws {
        let scratch = try TestDatabaseScratch.directory("bad-schema-startup")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let manager = DatabaseManager(preparingAt: url)
        try #require(manager.startupReadReceipt != nil)
        manager.disconnectForReset()

        let fixture = try Connection(url.path)
        try fixture.execute("""
            DROP TABLE schema_version;
            CREATE TABLE schema_version (unrelated INTEGER);
            """)
        manager.reopenAfterReset()
        let reopened = try #require(manager.db)
        #expect(try reopened.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        #expect(manager.startupReadReceipt == nil)
        manager.disconnectForReset()
    }

    @Test("Same-handle reset revokes generation before a failing teardown; only verified retry remints it")
    func failedResetRetiresPreparedReceipt() throws {
        let manager = DatabaseManager.createInMemory()
        let connection = try #require(manager.db)
        let original = try #require(manager.startupReadReceipt)
        try connection.execute("PRAGMA query_only=ON")
        #expect(throws: (any Error).self) { try manager.reset() }
        #expect(manager.db === connection)
        #expect(manager.startupReadReceipt == nil)
        #expect(manager.localCommandStorageStamp(expectedGeneration: original) == nil)
        try connection.execute("PRAGMA query_only=OFF")
        try manager.reset()
        let renewed = try #require(manager.startupReadReceipt)
        #expect(manager.db === connection)
        #expect(renewed != original)
        #expect(manager.localCommandStorageStamp(expectedGeneration: original) == nil)
        #expect(manager.localCommandStorageStamp(expectedGeneration: renewed) != nil)
        try DatabaseStartupReadVerification.verify(connection, schemaVersion: DatabaseManager.schemaVersion)
    }

    @Test("Matching schema version and named search table do not conceal an invalid search index")
    func ordinaryTableCannotPassForSearchIndex() throws {
        let scratch = try TestDatabaseScratch.directory("bad-search-startup")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("fixture.sqlite")
        let manager = DatabaseManager(preparingAt: url)
        try #require(manager.startupReadReceipt != nil)
        manager.disconnectForReset()

        let fixture = try Connection(url.path)
        try fixture.execute("""
            DROP TABLE messages_fts;
            CREATE TABLE messages_fts (content TEXT, session_title TEXT, file_paths TEXT, tool_names TEXT);
            """)
        manager.reopenAfterReset()
        let reopened = try #require(manager.db)
        #expect(try reopened.scalar("SELECT MAX(version) FROM schema_version") as? Int64
                == Int64(DatabaseManager.schemaVersion))
        #expect(try reopened.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 0)
        #expect(manager.startupReadReceipt == nil)
        manager.disconnectForReset()
    }
}
