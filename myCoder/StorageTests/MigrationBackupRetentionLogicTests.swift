import Testing
import Foundation
import MyCoderStorageTestSupport
import SQLite
@testable import MyCoderCore
@testable import MyCoderStorage

/// Книга улучшений, п. 5.4: бэкапы миграций БД не лежат вечно.
@Suite("Хранение бэкапов миграций (книга, п. 5.4)")
struct MigrationBackupRetentionLogicTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var matureLaunch: Date { now.addingTimeInterval(-31 * 86_400) }

    private func backup(_ name: String, daysAgo: Int) -> MigrationBackup {
        MigrationBackup(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            name: name,
            createdAt: now.addingTimeInterval(-Double(daysAgo) * 24 * 60 * 60),
            bytes: 1024
        )
    }

    @Test("Имена бэкапов миграций распознаются, прочие файлы нет")
    func nameFilter() {
        #expect(MigrationBackupRetentionLogic.isMigrationBackup("mycoder.db.pre-v9-backup"))
        #expect(!MigrationBackupRetentionLogic.isMigrationBackup("mycoder.db"))
        #expect(!MigrationBackupRetentionLogic.isMigrationBackup("mycoder.db-wal"))
        #expect(!MigrationBackupRetentionLogic.isMigrationBackup("notes-pre-v9-backup.txt"))
    }

    @Test("Три бэкапа, последний старше 30 дней: остаётся только самый новый")
    func keepsNewestDropsExpired() {
        let backups = [backup("db.pre-v8-backup", daysAgo: 55),
                       backup("db.pre-v7-backup", daysAgo: 60),
                       backup("db.pre-v9-backup", daysAgo: 40)]
        let (keep, expired) = MigrationBackupRetentionLogic.plan(
            backups: backups, now: now, verifiedLaunchAt: matureLaunch)
        #expect(keep.map(\.name) == ["db.pre-v9-backup"])
        #expect(expired.map(\.name) == ["db.pre-v8-backup", "db.pre-v7-backup"])
    }

    @Test("Самый новый хранится всегда, даже старше срока")
    func newestAlwaysKept() {
        let backups = [backup("db.pre-v9-backup", daysAgo: 90)]
        let (keep, expired) = MigrationBackupRetentionLogic.plan(
            backups: backups, now: now, verifiedLaunchAt: matureLaunch)
        #expect(keep.count == 1)
        #expect(expired.isEmpty)
    }

    @Test("Свежие бэкапы не трогаются")
    func recentKept() {
        let backups = [backup("db.pre-v9-backup", daysAgo: 1),
                       backup("db.pre-v8-backup", daysAgo: 10)]
        let (keep, expired) = MigrationBackupRetentionLogic.plan(
            backups: backups, now: now, verifiedLaunchAt: matureLaunch)
        #expect(keep.count == 2)
        #expect(expired.isEmpty)
    }

    @Test("Old files stay until 30 elapsed days after successful launch")
    func clockStartsAtVerifiedLaunch() {
        let backups = [backup("db.pre-v9-backup", daysAgo: 60),
                       backup("db.pre-v8-backup", daysAgo: 90)]
        let threshold = now.addingTimeInterval(-30 * 86_400)
        for launch in [nil, threshold.addingTimeInterval(1), now.addingTimeInterval(1)] as [Date?] {
            let plan = MigrationBackupRetentionLogic.plan(backups: backups, now: now, verifiedLaunchAt: launch)
            #expect(plan.keep == backups)
            #expect(plan.expired.isEmpty)
        }
        let atBoundary = MigrationBackupRetentionLogic.plan(
            backups: backups, now: now, verifiedLaunchAt: threshold)
        #expect(atBoundary.keep == [backups[0]])
        #expect(atBoundary.expired == [backups[1]])
    }

    @Test("An earlier launch, missing file date or tied latest dates cannot authorize cleanup")
    func ambiguousEvidencePreservesEveryBackup() {
        let newest = backup("db.pre-v9-backup", daysAgo: 45)
        let older = backup("db.pre-v8-backup", daysAgo: 60)
        let missingDate = MigrationBackup(url: older.url, name: older.name, createdAt: .distantPast, bytes: 1024)
        let tied = backup("db.pre-v8-backup", daysAgo: 45)
        let scenarios = [
            ([newest, older], now.addingTimeInterval(-46 * 86_400)),
            ([newest, missingDate], matureLaunch),
            ([newest, tied], matureLaunch),
        ]
        for (input, launch) in scenarios {
            let plan = MigrationBackupRetentionLogic.plan(backups: input, now: now, verifiedLaunchAt: launch)
            #expect(plan.keep.count == input.count)
            #expect(plan.expired.isEmpty)
        }
    }

    @Test("At 31 days the dry run keeps a copy that restores the original chat")
    func retainedCopyCanRestore() throws {
        try withOwnershipDirectory { directory in
            let newest = directory.appendingPathComponent("mycoder.db.pre-v9-backup")
            let older = directory.appendingPathComponent("mycoder.db.pre-v8-backup")
            for file in [newest, older] {
                try LegacyMigrationBackupFixture.create(at: file)
            }
            try setAge(newest, days: 40)
            try setAge(older, days: 60)
            let original = try Data(contentsOf: newest)
            var queued: [URL] = []
            let noReceipt = MigrationBackupRetentionLogic.prune(in: directory, now: now) { queued.append($0) }
            #expect(noReceipt.isEmpty)
            #expect(queued.isEmpty)
            let recent = now.addingTimeInterval(-29 * 86_400)
            let tooEarly = MigrationBackupRetentionLogic.prune(
                in: directory, now: now, verifiedLaunchAt: recent) { queued.append($0) }
            #expect(tooEarly.isEmpty)
            #expect(queued.isEmpty)
            let mature = MigrationBackupRetentionLogic.prune(
                in: directory, now: now, verifiedLaunchAt: matureLaunch) { queued.append($0) }
            #expect(mature.map(\.url) == [older])
            #expect(queued == [older])
            #expect(FileManager.default.fileExists(atPath: older.path), "Dry run does not move backups.")

            let retained = try Connection(newest.path, readonly: true)
            let restored = try Connection(directory.appendingPathComponent("restored-fixture.sqlite").path)
            let copy = try retained.backup(usingConnection: restored)
            try copy.step()
            copy.finish()
            #expect(try restored.scalar("SELECT title FROM sessions WHERE id='fixture-chat'") as? String == "Fixture")
            #expect(try restored.scalar("SELECT content FROM messages WHERE id='fixture-message'") as? String == "Fixture")
            let bytesAfterRestore = try Data(contentsOf: newest)
            #expect(original == bytesAfterRestore)
        }
    }

    @Test("Automatic cleanup expires only the three shipped myCoder backup names")
    func keepsForeignFilesOutOfAutomaticCleanup() throws {
        try withOwnershipDirectory { directory in
            let newest = directory.appendingPathComponent("mycoder.db.pre-v9-backup")
            try LegacyMigrationBackupFixture.create(at: newest)
            try setAge(newest, days: 40)
            let older = ["mycoder.db.pre-v7-backup", "mycoder.db.pre-v8-backup"]
            let foreign = ["notes.db.pre-v8-backup", "mycoder.db.pre-vword-backup",
                           "mycoder.db.pre-v8-extra-backup", "mycoder.db.pre-v07-backup",
                           "mycoder.db.pre-v10-backup"]
            for name in older + foreign {
                let url = directory.appendingPathComponent(name)
                try Data(name.utf8).write(to: url)
                try setAge(url, days: 60)
            }
            let before = try fixtureContents(directory)
            let listed = MigrationBackupRetentionLogic.backups(in: directory).map(\.name)
            #expect(Set(listed) == Set(older + foreign + [newest.lastPathComponent]),
                    "legacy manual listing is outside the automatic-cleanup change")
            var queued: [String] = []
            let selected = MigrationBackupRetentionLogic.prune(in: directory, now: now, verifiedLaunchAt: matureLaunch) {
                queued.append($0.lastPathComponent)
            }
            #expect(Set(selected.map(\.name)) == Set(older))
            #expect(Set(queued) == Set(older))
            let after = try fixtureContents(directory)
            #expect(before == after, "the callback is a dry-run and never moves a file")
        }
    }

    @Test("A newer foreign SQLite database cannot substitute for the only canonical backup")
    func foreignDatabaseDoesNotDisplaceCanonicalBackup() throws {
        try withOwnershipDirectory { directory in
            let canonical = directory.appendingPathComponent("mycoder.db.pre-v9-backup")
            let foreign = directory.appendingPathComponent("other-app.db.pre-v9-backup")
            try LegacyMigrationBackupFixture.create(at: canonical)
            try LegacyMigrationBackupFixture.create(at: foreign)
            try setAge(canonical, days: 90)
            try setAge(foreign, days: 4)
            #expect(MigrationBackupValidation.canRetain(foreign),
                    "ownership must be enforced separately from structural validation")
            let before = try fixtureContents(directory)
            var queued: [URL] = []
            let selected = MigrationBackupRetentionLogic.prune(in: directory, now: now, verifiedLaunchAt: matureLaunch) {
                queued.append($0)
            }
            #expect(selected.isEmpty)
            #expect(queued.isEmpty)
            let after = try fixtureContents(directory)
            #expect(before == after)
        }
    }

    /// - Input: a dry-run test that uses its own empty synthetic directory.
    /// - Output: none; propagates fixture errors.
    /// - What: isolates file names from the owner's application directory.
    /// - Dependencies: FileManager.temporaryDirectory.
    private func withOwnershipDirectory(_ body: (URL) throws -> Void) throws {
        let allocated = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("backup-ownership-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: allocated, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: allocated) }
        try body(allocated.resolvingSymlinksInPath())
    }

    /// - Input: synthetic file URL and its age in days.
    /// - Output: none; propagates fixture errors.
    /// - What: sets a fixed modification date before evaluating retention.
    /// - Dependencies: FileManager.setAttributes.
    private func setAge(_ url: URL, days: Int) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-Double(days) * 86_400)], ofItemAtPath: url.path)
    }

    /// - Input: synthetic fixture directory.
    /// - Output: bytes for each fixture name.
    /// - What: lets the test prove that no file was moved or changed.
    /// - Dependencies: contentsOfDirectory, Data.
    private func fixtureContents(_ directory: URL) throws -> [String: Data] {
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        return try Dictionary(uniqueKeysWithValues: names.map { name in
            (name, try Data(contentsOf: directory.appendingPathComponent(name)))
        })
    }

    @Test("Пустая папка и ошибка удаления не роняют запуск")
    func pruneIsBestEffort() throws {
        let allocated = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("backup-retention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: allocated, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: allocated) }
        let dir = allocated.resolvingSymlinksInPath()
        let none = MigrationBackupRetentionLogic.prune(in: dir, now: now) { _ in
            Issue.record("An empty directory must not invoke the callback.")
        }
        #expect(none.isEmpty)

        let old = dir.appendingPathComponent("mycoder.db.pre-v7-backup")
        let new = dir.appendingPathComponent("mycoder.db.pre-v9-backup")
        try "old".write(to: old, atomically: true, encoding: .utf8)
        try LegacyMigrationBackupFixture.create(at: new)
        try setAge(new, days: 40)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-60 * 24 * 60 * 60)], ofItemAtPath: old.path)
        var trashed: [URL] = []
        let expired = MigrationBackupRetentionLogic.prune(in: dir, now: now, verifiedLaunchAt: matureLaunch) { url in
            trashed.append(url)
            throw CocoaError(.fileWriteUnknown)
        }
        #expect(expired.map(\.name) == ["mycoder.db.pre-v7-backup"])
        #expect(trashed.map(\.lastPathComponent) == ["mycoder.db.pre-v7-backup"])
        // Ошибка удаления не роняет и не удаляет новый бэкап.
        #expect(FileManager.default.fileExists(atPath: new.path))
    }
}
