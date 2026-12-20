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
    /// Минимальный срок от подтверждённого запуска до рассмотрения старых копий.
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

    /// - Input: backups, current time and the verified success date for the latest migration.
    /// - Output: copies to retain and copies eligible for review; never moves a file.
    /// - What: starts the 30-day clock at successful launch, not at file creation.
    ///   Missing evidence, a later copy, or an ambiguous newest copy means preserve all.
    /// - Dependencies: none.
    package static func plan(backups: [MigrationBackup],
                             now: Date,
                             verifiedLaunchAt: Date?) -> (keep: [MigrationBackup], expired: [MigrationBackup]) {
        let ordered = backups.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.name < $1.name
        }
        guard let newest = ordered.first, let verifiedLaunchAt,
              now.timeIntervalSince(verifiedLaunchAt) >= Double(keepAgeDays) * 86_400,
              newest.createdAt <= verifiedLaunchAt,
              ordered.allSatisfy({ $0.createdAt > .distantPast }),
              ordered.dropFirst().first?.createdAt != newest.createdAt else {
            return (ordered, [])
        }
        return ([newest], Array(ordered.dropFirst()))
    }

    /// - Input: directory, current time, verified successful launch, filesystem and explicit callback.
    /// - Output: expired backups passed to the caller's callback, or none if verification fails.
    /// - What: refuses copies outside the migration writer's known names. The app does not call
    ///   this from startup; tests supply a dry-run callback rather than moving anything.
    /// - Dependencies: backups, plan, MigrationBackupValidation.
    @discardableResult
    package static func prune(in directory: URL,
                              now: Date = Date(),
                              verifiedLaunchAt: Date? = nil,
                              fileManager: FileManager = .default,
                              trash: (URL) throws -> Void) -> [MigrationBackup] {
        let owned = backups(in: directory, fileManager: fileManager) { automaticBackupNames.contains($0) }
        let (keep, expired) = plan(backups: owned, now: now, verifiedLaunchAt: verifiedLaunchAt)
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
