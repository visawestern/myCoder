import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// A fresh database starts at the latest schema version immediately: no
/// 1→latest migration chain, no per-version log spam on every test/reset.
@MainActor
@Suite("Database fresh version stamp", .serialized)
struct DatabaseFreshVersionTests {

    private func scalarInt(_ db: DatabaseManager, _ sql: String) throws -> Int? {
        let connection = try #require(db.db)
        let value = try connection.scalar(sql)
        if let int = value as? Int { return int }
        if let int64 = value as? Int64 { return Int(int64) }
        return nil
    }

    @Test("fresh database is stamped at the latest version immediately")
    func freshStamp() throws {
        let db = DatabaseManager(inMemory: true)
        #expect(try scalarInt(db, "SELECT COALESCE(MAX(version), 0) FROM schema_version")
            == DatabaseManager.schemaVersion)
    }

    @Test("fresh database has the latest session columns and prompt tables")
    func freshSchema() throws {
        let db = DatabaseManager(inMemory: true)
        try db.insertProject(id: "p1", name: "P", path: "/tmp/p1")
        try db.insertSession(id: "s1", projectId: "p1", title: "Chat", directory: "/tmp/p1")
        // context_mode is a migration-9 column: usable right away.
        try db.setSessionContextMode(sessionId: "s1", modeRaw: "orchestrator")
        #expect(try db.getSessionContextMode(sessionId: "s1") == "orchestrator")
        // prompt_fragment is the migration-7 table: present on a fresh DB.
        #expect(try scalarInt(db,
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'prompt_fragment'") == 1)
    }
}
