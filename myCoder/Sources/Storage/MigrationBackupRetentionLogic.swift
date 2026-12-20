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

    /// - Input: имя файла.
    /// - Output: true для бэкапа миграции.
    /// - What: `*.pre-vN-backup`.
    /// - Dependencies: нет.
    package static func isMigrationBackup(_ name: String) -> Bool {
        name.contains(".pre-v") && name.hasSuffix("-backup")
    }

    /// - Input: папка БД и файловый менеджер.
    /// - Output: бэкапы миграций (новые первыми).
    /// - What: читает размер и дату изменения; читаемые файлы не теряются.
    /// - Dependencies: `isMigrationBackup`.
    package static func backups(in directory: URL, fileManager: FileManager = .default) -> [MigrationBackup] {
        guard let names = AppLog.attempt("List migration backups in \(directory.path)", {
            try fileManager.contentsOfDirectory(atPath: directory.path)
        }) else { return [] }
        let result: [MigrationBackup] = names.filter(isMigrationBackup).compactMap { name in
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
    /// - What: preserves every copy if the newest cannot be checked safely.
    /// - Dependencies: backups, plan, MigrationBackupValidation.
    @discardableResult
    package static func prune(in directory: URL,
                              now: Date = Date(),
                              fileManager: FileManager = .default,
                              trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> [MigrationBackup] {
        let (keep, expired) = plan(backups: backups(in: directory, fileManager: fileManager), now: now)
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
