import Foundation
import SQLite
import Synchronization
import Testing
import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Physical SQLite storage inventory")
struct StorageDatabaseFileSetTests {
    @Test("Two namespaces count one database, WAL and shared-memory file")
    func countsSharedWALDatabaseOnce() throws {
        let home = try TestDatabaseScratch.directory("shared-database-inventory")
        defer { TestDatabaseScratch.cleanup(home) }
        let url = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: home)
        let first = try ProjectDatabaseManager.openConnection(
            atFileURL: url, projectPath: home.appendingPathComponent("one").path, tablePrefix: "p_0000000000000001"
        )
        let second = try ProjectDatabaseManager.openConnection(
            atFileURL: url, projectPath: home.appendingPathComponent("two").path, tablePrefix: "p_0000000000000002"
        )
        try first.insertSession(id: "a", title: "First", directory: home.path)
        try second.insertSession(id: "b", title: "Second", directory: home.path)
        let main = try fileBytes(url)
        let wal = try fileBytes(URL(fileURLWithPath: url.path + "-wal"))
        let shm = try fileBytes(URL(fileURLWithPath: url.path + "-shm"))
        #expect(main > 0 && wal > 0 && shm > 0)

        var inventory = StorageDatabaseFileSet()
        #expect(inventory.uncountedBytes(for: first.databaseFileURL) == main + wal + shm)
        #expect(inventory.uncountedBytes(for: second.databaseFileURL) == 0)
        #expect(try first.sessionCount() == 1)
        #expect(try second.sessionCount() == 1)
    }

    @Test("Aliases do not duplicate bytes or compaction attempts; distinct database files still count")
    func claimsPhysicalFilesOnce() throws {
        let home = try TestDatabaseScratch.directory("shared-database-alias")
        defer { TestDatabaseScratch.cleanup(home) }
        let primary = home.appendingPathComponent("primary.db")
        let symlink = home.appendingPathComponent("symlink.db")
        let hardlink = home.appendingPathComponent("hardlink.db")
        let secondary = home.appendingPathComponent("secondary.db")
        // Byte markers suffice for testing file identity. Never run VACUUM.
        try Data([1, 2, 3]).write(to: primary)
        try Data([4, 5]).write(to: URL(fileURLWithPath: primary.path + "-journal"))
        try Data([6, 7, 8, 9]).write(to: secondary)
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: primary)
        try FileManager.default.linkItem(at: primary, to: hardlink)

        var inventory = StorageDatabaseFileSet()
        #expect(inventory.uncountedBytes(for: symlink) == 5)
        #expect(inventory.uncountedBytes(for: primary) == 0)
        #expect(inventory.uncountedBytes(for: hardlink) == 0)
        #expect(inventory.uncountedBytes(for: secondary) == 4)

        var pass = StorageDatabaseFileSet()
        let attempts = [primary, symlink, hardlink, primary, secondary].filter { pass.claimVacuum(for: $0) }
        #expect(attempts == [primary, secondary])
        // No success acknowledgement was supplied: a repeat after failure is still skipped.
        let retried = pass.claimVacuum(for: primary)
        #expect(!retried)
    }

    @Test("An in-memory database adds no disk usage")
    func memoryDatabaseHasNoBytes() {
        let database = DatabaseManager.createInMemory()
        var inventory = StorageDatabaseFileSet()
        #expect(database.persistentDatabaseURL == nil)
        #expect(inventory.uncountedBytes(for: database.persistentDatabaseURL) == 0)
    }

    // The actual VACUUM statements (not only claims) are counted with SQLite's
    // trace hook, and physical compaction must also preserve both namespaces.
    @Test("SQLite compacts once per backing file and keeps both project histories", arguments: [false, true])
    func vacuumsSharedDatabaseOnce(appFails: Bool) throws {
        let home = try TestDatabaseScratch.directory("shared-database-compaction")
        defer { TestDatabaseScratch.cleanup(home) }
        let shared = home.appendingPathComponent("shared.sqlite")
        let distinct = home.appendingPathComponent("distinct.sqlite")
        let app = try Connection(shared.path)
        let first = try ProjectDatabaseManager.openConnection(
            atFileURL: shared, projectPath: home.appendingPathComponent("one").path,
            tablePrefix: "p_0000000000000001"
        )
        let second = try ProjectDatabaseManager.openConnection(
            atFileURL: shared, projectPath: home.appendingPathComponent("two").path,
            tablePrefix: "p_0000000000000002"
        )
        let other = try ProjectDatabaseManager.openConnection(
            atFileURL: distinct, projectPath: home.appendingPathComponent("three").path,
            tablePrefix: "p_0000000000000003"
        )
        try first.insertSession(id: "same-id", title: "First", directory: home.path)
        try second.insertSession(id: "same-id", title: "Second", directory: home.path)
        try other.insertSession(id: "same-id", title: "Third", directory: home.path)
        try makeFreePages(on: app)
        try makeFreePages(on: other.db)
        let sharedFreePages = try freePages(on: app)
        let otherFreePages = try freePages(on: other.db)
        try #require(sharedFreePages > 0 && otherFreePages > 0)
        let statements = Mutex<[String]>([])
        for (connection, owner) in [(app, "app"), (first.db, "first"), (second.db, "second"), (other.db, "other")] {
            connection.trace { sql in
                guard sql.trimmingCharacters(in: .whitespacesAndNewlines) == "VACUUM" else { return }
                statements.withLock { $0.append(owner) }
            }
        }
        defer {
            for connection in [app, first.db, second.db, other.db] {
                connection.trace(nil)
            }
        }
        // SQLite rejects VACUUM inside this transaction. The other file must
        // still compact, and neither alias may retry the shared file.
        if appFails { try app.execute("BEGIN") }
        var failures: [String] = []
        StorageDatabaseCompaction.run(
            appURL: shared, appVacuum: { try app.execute("VACUUM") }, projects: [first, second, other]
        ) { label, _ in
            failures.append(label)
        }
        if appFails { try app.execute("ROLLBACK") }

        #expect(statements.withLock { $0 } == ["app", "other"])
        #expect(failures == (appFails ? ["vacuum"] : []))
        #expect(try freePages(on: app) == (appFails ? sharedFreePages : 0))
        #expect(try freePages(on: other.db) == 0)
        #expect(try first.getAllSessions().map(\.title) == ["First"])
        #expect(try second.getAllSessions().map(\.title) == ["Second"])
        #expect(try other.getAllSessions().map(\.title) == ["Third"])
    }

    private func makeFreePages(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE compaction_fixture (payload BLOB);
            INSERT INTO compaction_fixture VALUES (zeroblob(1048576));
            DROP TABLE compaction_fixture;
            """)
    }

    private func freePages(on db: Connection) throws -> Int64 {
        let value = try db.scalar("PRAGMA freelist_count")
        return try #require(value as? Int64)
    }

    private func fileBytes(_ url: URL) throws -> UInt64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attrs[.size] as? NSNumber).uint64Value
    }
}
