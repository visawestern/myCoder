import Foundation
import Testing
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Migration backups after verified app launch")
struct MigrationBackupLaunchTests {
    private let day: TimeInterval = 86_400

    private func withBackups(_ body: (URL, DatabaseManager, [URL], Date) throws -> Void) throws {
        let root = try TestDatabaseScratch.directory("backup-launch")
        defer { TestDatabaseScratch.cleanup(root) }
        // Use whole seconds so SQLite REAL round-tripping cannot shift the exact 30-day boundary.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let files = [7, 8, 9].map { root.appendingPathComponent("mycoder.db.pre-v\($0)-backup") }
        for (index, url) in files.enumerated() {
            try LegacyMigrationBackupFixture.create(at: url)
            let date = now.addingTimeInterval(Double(index - 60) * day)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        let manager = DatabaseManager(preparingAt: root.appendingPathComponent("mycoder.db"))
        defer { manager.disconnectForReset() }
        try body(root, manager, files, now)
    }

    @Test("No move before 30 days, then only two old copies move into the fixture")
    func verifiedReopen() throws {
        try withBackups { root, manager, files, now in
            let first = try #require(manager.startupReadReceipt)
            var moved: [URL] = []
            func move(_ url: URL) throws {
                try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("held-" + url.lastPathComponent))
                moved.append(url)
            }
            manager.retainMigrationBackups(after: first, now: now, trash: move)
            manager.disconnectForReset()
            manager.reopenAfterReset()
            let second = try #require(manager.startupReadReceipt)
            manager.retainMigrationBackups(after: first, now: now + 31 * day, trash: move)
            manager.retainMigrationBackups(after: second, now: now + 30 * day - 1, trash: move)
            #expect(moved.isEmpty)
            manager.retainMigrationBackups(after: second, now: now + 30 * day, trash: move)
            #expect(Set(moved) == Set(files.prefix(2)))
            #expect(MigrationBackupValidation.canRetain(files[2]))
        }
    }

    @Test("A replaced copy restarts the clock, and broken startup reads block cleanup")
    func changedInventory() throws {
        try withBackups { _, manager, files, now in
            let receipt = try #require(manager.startupReadReceipt)
            let refuse: (URL) -> Void = { _ in Issue.record("Unexpected cleanup") }
            manager.retainMigrationBackups(after: receipt, now: now, trash: refuse)
            try FileManager.default.setAttributes([.modificationDate: now - day], ofItemAtPath: files[2].path)
            manager.retainMigrationBackups(after: receipt, now: now + 31 * day, trash: refuse)
            let db = try #require(manager.db)
            try db.execute("DROP TRIGGER messages_au")
            manager.retainMigrationBackups(after: receipt, now: now + 62 * day, trash: refuse)
        }
    }
}
