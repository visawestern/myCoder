import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("Message search follows actual content changes")
struct MessageSearchTriggerTests {
    private let usage = UsageCapture(
        promptTokens: 5, completionTokens: 3, costUSD: 0.01, modelID: "fixture", providerID: "fixture"
    )

    @Test(arguments: [false, true])
    func globalSchema(hasPreviousTrigger: Bool) throws {
        let db = DatabaseManager(inMemory: true)
        let connection = try #require(db.db)
        try db.insertProject(id: "p", name: "Fixture", path: "/synthetic-search")
        try db.insertSession(id: "s", projectId: "p", title: "Fixture", directory: "/synthetic-search")
        try exercise(
            connection: connection, table: "messages", index: "messages_fts", trigger: "messages_au",
            hasPreviousTrigger: hasPreviousTrigger, install: { try db.createFTS5Index(on: connection) },
            save: { text, finished in
                try db.insertMessage(id: "m", sessionId: "s", role: "assistant", content: text, isFinished: finished)
            },
            updateUsage: { try db.updateMessageTokens(id: "m", usage: usage) },
            search: { try db.searchMessages(query: $0) }
        )
    }

    @Test(arguments: [false, true])
    func namespacedSchema(hasPreviousTrigger: Bool) throws {
        let db = try ProjectDatabaseManager.createInMemory(projectPath: "/synthetic-project-search")
        try db.insertSession(id: "s", title: "Fixture", directory: "/synthetic-project-search")
        try exercise(
            connection: db.db, table: db.tableName(base: "messages"), index: db.tableName(base: "messages_fts"),
            trigger: db.tableName(base: "messages_au"), hasPreviousTrigger: hasPreviousTrigger,
            install: { try db.createFTS5Index() },
            save: { text, finished in
                try db.insertMessage(id: "m", sessionId: "s", role: "assistant", content: text, isFinished: finished)
            },
            updateUsage: { try db.updateMessageTokens(id: "m", usage: usage) },
            search: { try db.searchMessages(query: $0) }
        )
    }

    @Test("Restore creates its missing search trigger inside the existing transaction")
    func projectRestoreReinstallsSearchTrigger() throws {
        let directory = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("search-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("Could not remove fixture: \(error)") }
        }
        let manager = try ProjectDatabaseManager.openConnection(
            atFileURL: directory.appendingPathComponent("project.db"),
            projectPath: directory.path,
            tablePrefix: "p_0000000000000003"
        )
        try manager.insertSession(id: "s", title: "Fixture", directory: directory.path)
        try manager.insertMessage(id: "m", sessionId: "s", role: "user", content: "originalword", isFinished: true)
        let backup = directory.appendingPathComponent("backup.db")
        try ProjectNamespaceTransfer.export(manager: manager, to: backup)
        try manager.insertMessage(id: "m", sessionId: "s", role: "user", content: "latestword", isFinished: true)
        #expect(try manager.searchMessages(query: "latestword") == ["m"])

        try ProjectNamespaceTransfer.replace(from: backup, into: manager)

        #expect(try manager.searchMessages(query: "originalword") == ["m"])
        #expect(try manager.searchMessages(query: "latestword").isEmpty)
        try manager.insertMessage(id: "m", sessionId: "s", role: "user", content: "afterrestore", isFinished: true)
        #expect(try manager.searchMessages(query: "afterrestore") == ["m"])
        #expect(try manager.searchMessages(query: "originalword").isEmpty)
    }

    private func exercise(
        connection: Connection, table: String, index: String, trigger: String, hasPreviousTrigger: Bool,
        install: () throws -> Void, save: (String, Bool) throws -> Void,
        updateUsage: () throws -> Bool, search: (String) throws -> [String]
    ) throws {
        if hasPreviousTrigger {
            try connection.execute("DROP TRIGGER \(trigger)")
            try connection.execute("""
                CREATE TRIGGER \(trigger) AFTER UPDATE ON \(table) BEGIN
                    DELETE FROM \(index) WHERE rowid = old.rowid;
                    INSERT INTO \(index)(rowid, content, session_title, file_paths, tool_names)
                    VALUES (new.rowid, new.content, '', '', '');
                END
                """)
        }

        try save("originalword", false)
        #expect(try search("originalword") == ["m"])
        try connection.run("UPDATE \(index) SET session_title = 'receipt'")

        if hasPreviousTrigger {
            try install()
            #expect(try search("originalword") == ["m"])
        }
        let schema = try connection.scalar("PRAGMA schema_version") as? Int64
        try install()
        #expect((try connection.scalar("PRAGMA schema_version") as? Int64) == schema)
        #expect((try connection.scalar("SELECT session_title FROM \(index)") as? String) == "receipt")

        // This direct no-op assignment counts as one base-table write, not
        // a deletion/reinsert of the virtual FTS row.
        let before = connection.totalChanges
        try connection.run("UPDATE \(table) SET content = content WHERE id = 'm'")
        #expect(connection.totalChanges - before == 1)

        try save("originalword", true)
        let recorded = try updateUsage()
        #expect(recorded)
        #expect((try connection.scalar("SELECT session_title FROM \(index)") as? String) == "receipt")
        #expect((try connection.scalar("SELECT prompt_tokens FROM \(table)") as? Int64) == 5)
        #expect(try search("originalword") == ["m"])

        try save("newword", true)
        #expect(try search("newword") == ["m"])
        #expect(try search("originalword").isEmpty)

        #expect(throws: IntentionalRollback.self) {
            try connection.transaction {
                try save("cancelledword", true)
                #expect(try search("cancelledword") == ["m"])
                throw IntentionalRollback.fixture
            }
        }
        #expect(try search("cancelledword").isEmpty)
        #expect(try search("newword") == ["m"])

        // Index identity is the message rowid, even if a data move leaves the text unchanged.
        let rowID = try #require(try connection.scalar("SELECT rowid FROM \(table)") as? Int64)
        try connection.run("UPDATE \(table) SET rowid = rowid + 100")
        #expect((try connection.scalar("SELECT rowid FROM \(index)") as? Int64) == rowID + 100)
        #expect(try search("newword") == ["m"])

        try connection.run("DELETE FROM \(table) WHERE id = 'm'")
        #expect(try search("newword").isEmpty)
        #expect((try connection.scalar("SELECT COUNT(*) FROM \(index)") as? Int64) == 0)
    }

    private enum IntentionalRollback: Error { case fixture }
}
