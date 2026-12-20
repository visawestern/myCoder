import Foundation
import MyCoderCore

/// Один бэкап БД перед миграцией (`mycoder.db.pre-vN-backup`).
package struct MigrationBackup: Equatable, Sendable {
    package let url: URL
    package let name: String
    package let createdAt: Date
    package let bytes: UInt64

    package init(url: URL, name: String, createdAt: Date, bytes: UInt64) {
        self.url = url
        self.name = name
        self.createdAt = createdAt
        self.bytes = bytes
    }
}

/// Политика хранения бэкапов миграций (книга улучшений, п. 5.4): самый новый
/// бэкап хранится всегда, более старые удаляются через 30 дней после успешного
/// запуска новой версии. Удаление — в Корзину, не безвозвратное.
package enum MigrationBackupRetentionLogic {
    /// Сколько дней живёт бэкап старше самого нового.
    package static let keepAgeDays = 30

    // Only these versions shipped a file backup of the canonical global database.
    // Extend deliberately with the migration writer, never by accepting arbitrary suffixes.
    private static let automaticBackupNames: Set<String> = Set([7, 8, 9].map {
        "\(MyCoderPaths.globalDatabaseFilename).pre-v\($0)-backup"
    })

    /// - Input: имя файла.
    /// - Output: true для бэкапа миграции.
    /// - What: `*.pre-vN-backup`.
    /// - Dependencies: нет.
    package static func isMigrationBackup(_ name: String) -> Bool {
        name.contains(".pre-v") && name.hasSuffix("-backup")
    }

    /// - Input: папка БД и файловый менеджер.
    /// - Output: бэкапы миграций (новые первыми).
    /// - What: читает размер и дату изменения для ручного просмотра, включая старые имена.
    /// - Dependencies: `isMigrationBackup`.
    package static func backups(in directory: URL, fileManager: FileManager = .default) -> [MigrationBackup] {
        backups(in: directory, fileManager: fileManager, matching: isMigrationBackup)
    }

    /// - Input: containing directory, file manager and caller-specific name filter.
    /// - Output: matching file records ordered newest first.
    /// - What: filters names before reading file attributes.
    /// - Dependencies: FileManager, AppLog.
    private static func backups(in directory: URL,
                                fileManager: FileManager,
                                matching matches: (String) -> Bool) -> [MigrationBackup] {
        guard let names = AppLog.attempt("List migration backups in \(directory.path)", {
            try fileManager.contentsOfDirectory(atPath: directory.path)
        }) else { return [] }
        let result: [MigrationBackup] = names.filter(matches).compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let attrs = AppLog.attempt("Read migration backup \(name)", {
                try fileManager.attributesOfItem(atPath: url.path)
            }) else { return nil }
            return MigrationBackup(
                url: url,
                name: name,
                createdAt: (attrs[.modificationDate] as? Date) ?? .distantPast,
                bytes: (attrs[.size] as? NSNumber)?.uint64Value ?? 0
            )
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    /// - Input: бэкапы, «сейчас», срок хранения.
    /// - Output: что оставить и что устарело.
    /// - What: самый новый остаётся всегда (даже старше срока) — это бэкап
    ///   последней миграции; остальные уходят после `keepAgeDays`.
    /// - Dependencies: нет.
    package static func plan(backups: [MigrationBackup],
                             now: Date = Date(),
                             keepAgeDays: Int = keepAgeDays) -> (keep: [MigrationBackup], expired: [MigrationBackup]) {
        guard let newest = backups.first else { return ([], []) }
        let cutoff = now.addingTimeInterval(-Double(max(0, keepAgeDays)) * 24 * 60 * 60)
        var keep: [MigrationBackup] = [newest]
        var expired: [MigrationBackup] = []
        for backup in backups.dropFirst() {
            if backup.createdAt < cutoff {
                expired.append(backup)
            } else {
                keep.append(backup)
            }
        }
        return (keep, expired)
    }

    /// - Input: папка БД, «сейчас», файловый менеджер и удалятель (по умолчанию
    ///   Корзина).
    /// - Output: expired backups considered for Trash, or none if verification fails.
    /// - What: considers only known files from the canonical migration writer and preserves
    ///   every copy if the newest of those cannot be checked safely.
    /// - Dependencies: backups, plan, MigrationBackupValidation.
    @discardableResult
    package static func prune(in directory: URL,
                              now: Date = Date(),
                              fileManager: FileManager = .default,
                              trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> [MigrationBackup] {
        let owned = backups(in: directory, fileManager: fileManager) { automaticBackupNames.contains($0) }
        let (keep, expired) = plan(backups: owned, now: now)
        guard !expired.isEmpty else { return [] }
        guard let newest = keep.first,
              expired.allSatisfy({ MigrationBackupValidation.isRegularFile($0.url) }),
              MigrationBackupValidation.canRetain(newest.url) else {
            AppLog.append("⚠️ Migration backup cleanup skipped: the retained backup could not be safely verified.")
            return []
        }
        for backup in expired {
            AppLog.attempt("Move expired migration backup \(backup.name) to Trash") {
                try trash(backup.url)
            }
        }
        return expired
    }
}
