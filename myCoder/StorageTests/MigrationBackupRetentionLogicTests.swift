import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage

/// Книга улучшений, п. 5.4: бэкапы миграций БД не лежат вечно.
@Suite("Хранение бэкапов миграций (книга, п. 5.4)")
struct MigrationBackupRetentionLogicTests {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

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
        let backups = [backup("db.pre-v9-backup", daysAgo: 5),
                       backup("db.pre-v8-backup", daysAgo: 40),
                       backup("db.pre-v7-backup", daysAgo: 60)]
        let (keep, expired) = MigrationBackupRetentionLogic.plan(backups: backups, now: now)
        #expect(keep.map(\.name) == ["db.pre-v9-backup"])
        #expect(expired.map(\.name) == ["db.pre-v8-backup", "db.pre-v7-backup"])
    }

    @Test("Самый новый хранится всегда, даже старше срока")
    func newestAlwaysKept() {
        let backups = [backup("db.pre-v9-backup", daysAgo: 90)]
        let (keep, expired) = MigrationBackupRetentionLogic.plan(backups: backups, now: now)
        #expect(keep.count == 1)
        #expect(expired.isEmpty)
    }

    @Test("Свежие бэкапы не трогаются")
    func recentKept() {
        let backups = [backup("db.pre-v9-backup", daysAgo: 1),
                       backup("db.pre-v8-backup", daysAgo: 10)]
        let (keep, expired) = MigrationBackupRetentionLogic.plan(backups: backups, now: now)
        #expect(keep.count == 2)
        #expect(expired.isEmpty)
    }

    @Test("Пустая папка и ошибка удаления не роняют запуск")
    func pruneIsBestEffort() throws {
        let allocated = FileManager.default.temporaryDirectory
            .appendingPathComponent("backup-retention-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: allocated, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: allocated) }
        let dir = allocated.resolvingSymlinksInPath()
        #expect(MigrationBackupRetentionLogic.prune(in: dir, now: now).isEmpty)

        let old = dir.appendingPathComponent("mycoder.db.pre-v7-backup")
        let new = dir.appendingPathComponent("mycoder.db.pre-v9-backup")
        try "old".write(to: old, atomically: true, encoding: .utf8)
        try LegacyMigrationBackupFixture.create(at: new)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-60 * 24 * 60 * 60)], ofItemAtPath: old.path)
        var trashed: [URL] = []
        let expired = MigrationBackupRetentionLogic.prune(in: dir, now: now) { url in
            trashed.append(url)
            throw CocoaError(.fileWriteUnknown)
        }
        #expect(expired.map(\.name) == ["mycoder.db.pre-v7-backup"])
        #expect(trashed.map(\.lastPathComponent) == ["mycoder.db.pre-v7-backup"])
        // Ошибка удаления не роняет и не удаляет новый бэкап.
        #expect(FileManager.default.fileExists(atPath: new.path))
    }
}
