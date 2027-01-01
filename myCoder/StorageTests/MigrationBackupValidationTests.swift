import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Automatic backup cleanup requires one verified copy")
struct MigrationBackupValidationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var matureLaunch: Date { now.addingTimeInterval(-31 * 86_400) }

    @Test("Verified legacy chat tables retain the newest copy and plan normal expiry")
    func verifiedRetentionUnchanged() throws {
        try withFixture { root, old, newest in
            try LegacyMigrationBackupFixture.create(at: newest)
            try age(newest, days: 45)
            let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            let originalBytes = try Data(contentsOf: newest)
            var trashCalls: [String] = []
            let chosen = MigrationBackupRetentionLogic.prune(in: root, now: now, verifiedLaunchAt: matureLaunch, trash: { url in
                trashCalls.append(url.lastPathComponent)
            })
            let after = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
            let afterBytes = try Data(contentsOf: newest)
            #expect(MigrationBackupValidation.canRetain(newest))
            #expect(originalBytes == afterBytes)
            #expect(chosen.map(\.url) == [old])
            #expect(trashCalls == [old.lastPathComponent])
            #expect(before == after, "read-only validation must not produce journals or change the fixture")
        }
    }

    @Test("No automatic cleanup when retained file is unusable or a symlink",
          arguments: ["empty", "malformed", "unrelated", "wrong columns", "wrong types", "damaged page", "symlink"])
    func unverifiedRetainsEverything(kind: String) throws {
        try withFixture { root, old, newest in
            switch kind {
            case "empty":
                try Data().write(to: newest)
            case "malformed":
                try Data(repeating: 0x78, count: 120).write(to: newest)
            case "unrelated":
                let db = try Connection(newest.path)
                try db.execute("CREATE TABLE notes(id TEXT);")
            case "wrong columns":
                let db = try Connection(newest.path)
                try db.execute("CREATE TABLE sessions(id TEXT); CREATE TABLE messages(id TEXT);")
            case "wrong types":
                try LegacyMigrationBackupFixture.create(at: newest, timestampType: "TEXT")
            case "damaged page":
                try LegacyMigrationBackupFixture.create(at: newest)
                try damageMessagePage(at: newest)
            default:
                let target = root.appendingPathComponent("local-fixture.database")
                try LegacyMigrationBackupFixture.create(at: target)
                try FileManager.default.createSymbolicLink(at: newest, withDestinationURL: target)
            }
            if kind == "symlink" {
                let names = MigrationBackupRetentionLogic.backups(in: root)
                let newestStamp = try #require(names.first(where: { $0.url == newest })?.createdAt)
                return assertBlockedCleanup(root: root, old: old, newest: newest,
                                                now: newestStamp.addingTimeInterval(32 * 86_400),
                                                launch: newestStamp.addingTimeInterval(86_400))
            }
            try age(newest, days: 45)
            assertBlockedCleanup(root: root, old: old, newest: newest, now: now, launch: matureLaunch)
        }
    }

    private func assertBlockedCleanup(root: URL, old: URL, newest: URL, now: Date, launch: Date) {
        var trashCalls: [String] = []
        let chosen = MigrationBackupRetentionLogic.prune(in: root, now: now, verifiedLaunchAt: launch) { url in
            trashCalls.append(url.lastPathComponent)
        }
        #expect(!MigrationBackupValidation.canRetain(newest))
        #expect(chosen.isEmpty)
        #expect(trashCalls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: old.path))
    }

    @Test("A locked otherwise valid backup causes no automatic Trash calls")
    func lockedRetainsEverything() throws {
        try withFixture { root, _, newest in
            try LegacyMigrationBackupFixture.create(at: newest)
            try age(newest, days: 45)
            let locker = try Connection(newest.path)
            try locker.execute("BEGIN EXCLUSIVE TRANSACTION")
            defer { try? locker.execute("ROLLBACK") }
            let busy = MigrationBackupValidation.canRetain(newest)
            var trashCalls: [String] = []
            let chosen = MigrationBackupRetentionLogic.prune(in: root, now: now, verifiedLaunchAt: matureLaunch, trash: { url in
                trashCalls.append(url.lastPathComponent)
            })
            #expect(!busy)
            #expect(chosen.isEmpty)
            #expect(trashCalls.isEmpty)
            try locker.execute("ROLLBACK")
            #expect(MigrationBackupValidation.canRetain(newest))
        }
    }

    @Test("Verification fails closed on a spent budget, over-limit file or pending sidecar")
    func limitsAndSidecars() throws {
        try withFixture { _, _, newest in
            try LegacyMigrationBackupFixture.create(at: newest)
            #expect(!MigrationBackupValidation.canRetain(newest, timeBudgetNanoseconds: 0))
            let wal = URL(fileURLWithPath: newest.path + "-wal")
            try Data().write(to: wal)
            #expect(!MigrationBackupValidation.canRetain(newest))
            try FileManager.default.removeItem(at: wal)
            let handle = try FileHandle(forWritingTo: newest)
            try handle.truncate(atOffset: 64 * 1024 * 1024 + 1)
            try handle.close()
            #expect(!MigrationBackupValidation.canRetain(newest))
        }
    }

    private func withFixture(_ test: (URL, URL, URL) throws -> Void) throws {
        let allocated = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("migration-backup-verify-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: allocated, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: allocated) }
        let directory = allocated.resolvingSymlinksInPath()
        let old = directory.appendingPathComponent("mycoder.db.pre-v8-backup")
        let newest = directory.appendingPathComponent("mycoder.db.pre-v9-backup")
        try LegacyMigrationBackupFixture.create(at: old)
        try age(old, days: 60)
        try test(directory, old, newest)
    }

    private func damageMessagePage(at url: URL) throws {
        let messagePage: Int64
        let pageSize: Int64
        do {
            let db = try Connection(url.path, readonly: true)
            let page = try db.scalar("SELECT rootpage FROM sqlite_schema WHERE name='messages'") as? Int64
            let bytesPerPage = try db.scalar("PRAGMA page_size") as? Int64
            messagePage = try #require(page)
            pageSize = try #require(bytesPerPage)
        }
        try #require(messagePage > 1 && pageSize > 0)
        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }
        try writer.seek(toOffset: UInt64((messagePage - 1) * pageSize))
        // Break only the selected synthetic b-tree page, keeping the header and schema readable.
        try writer.write(contentsOf: Data([0]))
    }

    private func age(_ url: URL, days: Int) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-Double(days) * 86_400)], ofItemAtPath: url.path
        )
    }
}


/// The global chat tables as shaped before the v7–v9 optional features.
enum LegacyMigrationBackupFixture {
    static func create(at url: URL, timestampType: String = "INTEGER") throws {
        let db = try Connection(url.path)
        try db.execute("""
            PRAGMA journal_mode = DELETE;
            CREATE TABLE sessions(
                id TEXT PRIMARY KEY, project_id TEXT, title TEXT, directory TEXT,
                created_at \(timestampType), updated_at INTEGER
            );
            CREATE TABLE messages(
                id TEXT PRIMARY KEY, session_id TEXT, role TEXT, content TEXT,
                created_at INTEGER
            );
            INSERT INTO sessions VALUES('fixture-chat', 'fixture-project', 'Fixture', '/', 1, 2);
            INSERT INTO messages VALUES('fixture-message', 'fixture-chat', 'user', 'Fixture', 1);
            """)
    }
}
