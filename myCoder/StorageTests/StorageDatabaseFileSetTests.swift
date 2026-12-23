import Foundation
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

    private func fileBytes(_ url: URL) throws -> UInt64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attrs[.size] as? NSNumber).uint64Value
    }
}
