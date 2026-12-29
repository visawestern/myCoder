import Foundation
import MyCoderCore

/// Auto-backup of a project's namespace before potentially dangerous
/// operations (plan Раздел 8 п.49), with retention by count and by age.
///
/// Директива владельца 2026-12-13: `<project>/.mycoder` больше не существует.
/// Архивы лежат в глобальном каталоге приложения
/// (`~/.mycoder/project-backups/<prefix>/`), а не внутри проекта.
package enum ProjectAutoBackupLogic {

    /// The global backups directory for a project (created on demand).
    /// - Input: `projectPath` — String, `homeDirectory` — URL
    /// - Output: URL
    /// - What: The global backups directory for a project (created on demand).
    /// - Dependencies: `FileManager.default`, `ProjectDatabaseManager.resolveNamespacePrefix`, `MyCoderPaths.appDir`
    package static func backupDirectory(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: projectPath)
        return MyCoderPaths.appDir(homeDirectory: homeDirectory)
            .appendingPathComponent("project-backups", isDirectory: true)
            .appendingPathComponent(prefix, isDirectory: true)
    }

    /// Export the project's namespace (data in the single global database)
    /// into backups/ with a timestamped name. Returns the new backup URL, or
    /// nil when the project has no data yet.
    /// `homeDirectory` выбирает единую базу (для тестов с изолированным
    /// home).
    @discardableResult
    /// - Input: `projectPath` — String, `homeDirectory` — URL
    /// - Output: URL?
    /// - What: Export the project's namespace (data in the single global database) into backups/ with a timestamped name. Returns the new backup URL, or nil when the project has no data yet. `homeDirectory` выбирает единую базу (для тестов с изолированным home).
    /// - Dependencies: `FileManager.default`, `ProjectDatabaseManager.hasExistingDatabase`, `ProjectDatabaseManager.manager`, `ProjectNamespaceTransfer.estimatedSizeBytes`, `ISO8601DateFormatter`, `ProjectNamespaceTransfer.export`
    package static func createBackup(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL? {
        guard ProjectDatabaseManager.hasExistingDatabase(projectPath: projectPath, homeDirectory: homeDirectory) else {
            return nil
        }
        // Ошибка открытия или оценки размера уходит вызывающему: раньше она
        // выглядела как «у проекта нет данных», и копия молча не делалась.
        let manager = try ProjectDatabaseManager.manager(forProjectPath: projectPath, homeDirectory: homeDirectory)
        guard try ProjectNamespaceTransfer.estimatedSizeBytes(manager) > 0 else {
            return nil
        }
        let dir = backupDirectory(projectPath: projectPath, homeDirectory: homeDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "backup-\(ISO8601DateFormatter().string(from: Date())).db"
        let dest = dir.appendingPathComponent(name)
        try ProjectNamespaceTransfer.export(manager: manager, to: dest)
        return dest
    }

    /// List existing backups, newest first (used for retention decisions).
    /// - Input: `projectPath` — String, `homeDirectory` — URL
    /// - Output: [URL]
    /// - What: List existing backups, newest first (used for retention decisions).
    /// - Dependencies: `FileManager.default`
    package static func listBackups(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> [URL] {
        let dir = backupDirectory(projectPath: projectPath, homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey], options: [])
        return files
            .filter { $0.pathExtension == "db" }
            .sorted {
                creationDate(of: $0) > creationDate(of: $1)
            }
    }

    /// Prune backups: keep only the newest `keepCount`, and drop any older than
    /// `olderThanDays` days. Both criteria are applied independently.
    /// - Input: `projectPath` — String, `homeDirectory` — URL, `keepCount` — Int, `olderThanDays` — Int
    /// - Output: нет
    /// - What: Prune backups: keep only the newest `keepCount`, and drop any older than `olderThanDays` days. Both criteria are applied independently.
    /// - Dependencies: `FileManager.default`
    package static func prune(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        keepCount: Int = 5,
        olderThanDays: Int = 30
    ) throws {
        var backups = try listBackups(projectPath: projectPath, homeDirectory: homeDirectory)
        // Age-based pruning (newest last for efficient dropping).
        let cutoff = Date().addingTimeInterval(-Double(olderThanDays) * 86400)
        backups = backups.filter {
            creationDate(of: $0) > cutoff
        }
        // Count-based pruning: keep newest `keepCount` (list is newest-first).
        if backups.count > keepCount {
            backups.removeLast(backups.count - keepCount)
        }
        // Anything left that no longer satisfies the criteria is deleted.
        let survivors = Set(backups)
        for file in try listBackups(projectPath: projectPath, homeDirectory: homeDirectory)
        where !survivors.contains(file) {
            AppLog.attempt("Prune backup \(file.lastPathComponent)") {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Test helper: write a placeholder backup file (also used to simulate
    /// aged backups for retention tests).
    /// - Input: `name` — String, `projectPath` — String, `homeDirectory` — URL, `content` — String
    /// - Output: нет
    /// - What: Test helper: write a placeholder backup file (also used to simulate aged backups for retention tests).
    /// - Dependencies: `FileManager.default`
    package static func writeBackupFile(
        named name: String,
        in projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        content: String
    ) throws {
        let dir = backupDirectory(projectPath: projectPath, homeDirectory: homeDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try content.data(using: .utf8)?.write(to: dir.appendingPathComponent(name))
    }

    /// Move the newest backup to a global deleted-backups area so it survives
    /// the project's `.mycoder` directory being removed (plan п.49: the backup
    /// must outlive the deletion it was taken for). Returns the preserved URL.
    /// After the copy, the global area is pruned so it cannot grow unbounded
    /// (kept: newest `deletedKeepCount`, anything older than
    /// `deletedOlderThanDays`).
    @discardableResult
    /// - Input: `projectPath` — String, `homeDirectory` — URL, `deletedKeepCount` — Int, `deletedOlderThanDays` — Int
    /// - Output: URL?
    /// - What: Move the newest backup to a global deleted-backups area so it survives the project's `.mycoder` directory being removed (plan п.49: the backup must outlive the deletion it was taken for). Returns the preserved URL. After the copy, the global area is pruned so it cannot grow unbounded (kept: newest `deletedKeepCount`, anything older than `deletedOlderThanDays`).
    /// - Dependencies: `FileManager.default`, `ISO8601DateFormatter`
    package static func preserveForDeletion(projectPath: String,
                                    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                                    deletedKeepCount: Int = 10,
                                    deletedOlderThanDays: Int = 60) throws -> URL? {
        guard let newest = try listBackups(
            projectPath: projectPath, homeDirectory: homeDirectory
        ).first else { return nil }
        let deletedDir = deletedBackupsDirectory(homeDirectory: homeDirectory)
        try FileManager.default.createDirectory(at: deletedDir, withIntermediateDirectories: true)
        let folder = (projectPath as NSString).lastPathComponent
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let dest = deletedDir.appendingPathComponent("\(folder)-\(stamp).db")
        try FileManager.default.copyItem(at: newest, to: dest)
        AppLog.attempt("Prune deleted-project backups") {
            try pruneDeletedBackups(homeDirectory: homeDirectory,
                                    keepCount: deletedKeepCount,
                                    olderThanDays: deletedOlderThanDays)
        }
        return dest
    }

    /// - Input: The exact backup just created for the confirmed project, the project path and app home.
    /// - Output: Preserved backup outside the project folder.
    /// - What: Copy that backup only, without choosing by timestamp or pruning unrelated backups.
    /// - Dependencies: FileManager, backupDirectory, deletedBackupsDirectory.
    package static func preserveCreatedBackup(
        _ backup: URL, projectPath: String, homeDirectory: URL
    ) throws -> URL {
        let expected = backupDirectory(projectPath: projectPath, homeDirectory: homeDirectory).standardizedFileURL
        let info = try backup.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard backup.deletingLastPathComponent().standardizedFileURL == expected,
              info.isRegularFile == true, info.isSymbolicLink == false, (info.fileSize ?? 0) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let folder = deletedBackupsDirectory(homeDirectory: homeDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = URL(fileURLWithPath: projectPath).lastPathComponent
        let destination = folder.appendingPathComponent("\(name)-\(UUID().uuidString).db")
        try FileManager.default.copyItem(at: backup, to: destination)
        return destination
    }

    /// The global deleted-backups directory (created on demand).
    /// - Input: `homeDirectory` — URL
    /// - Output: URL
    /// - What: The global deleted-backups directory (created on demand).
    /// - Dependencies: `FileManager.default`, `MyCoderPaths.deletedBackupsDir`
    package static func deletedBackupsDirectory(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        MyCoderPaths.deletedBackupsDir(homeDirectory: homeDirectory)
    }

    /// Preserved backups, newest first (same ordering as `listBackups`).
    /// - Input: `homeDirectory` — URL
    /// - Output: [URL]
    /// - What: Preserved backups, newest first (same ordering as `listBackups`).
    /// - Dependencies: `FileManager.default`
    package static func listDeletedBackups(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [URL] {
        let dir = deletedBackupsDirectory(homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: dir.path) else { return [] }
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey], options: [])
        return files
            .filter { $0.pathExtension == "db" }
            .sorted {
                creationDate(of: $0) > creationDate(of: $1)
            }
    }

    /// Prune the global deleted-backups area: keep only the newest
    /// `keepCount`, and drop anything older than `olderThanDays` days. Both
    /// criteria are applied independently, mirroring `prune`.
    /// - Input: `homeDirectory` — URL, `keepCount` — Int, `olderThanDays` — Int
    /// - Output: нет
    /// - What: Prune the global deleted-backups area: keep only the newest `keepCount`, and drop anything older than `olderThanDays` days. Both criteria are applied independently, mirroring `prune`.
    /// - Dependencies: `FileManager.default`
    package static func pruneDeletedBackups(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                                    keepCount: Int = 10,
                                    olderThanDays: Int = 60) throws {
        var backups = try listDeletedBackups(homeDirectory: homeDirectory)
        let cutoff = Date().addingTimeInterval(-Double(olderThanDays) * 86400)
        backups = backups.filter {
            creationDate(of: $0) > cutoff
        }
        if backups.count > keepCount {
            backups.removeLast(backups.count - keepCount)
        }
        let survivors = Set(backups)
        for file in try listDeletedBackups(homeDirectory: homeDirectory) where !survivors.contains(file) {
            AppLog.attempt("Prune deleted-project backup \(file.lastPathComponent)") {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Дата создания файла копии для сортировки и срока хранения.
    ///
    /// - Input: `url` — файл копии из только что прочитанного каталога.
    /// - Output: дата создания или `.distantPast`.
    /// - What: читает `creationDateKey`; нечитаемая дата считается самой старой.
    /// - Dependencies: `URL.resourceValues`.
    private static func creationDate(of url: URL) -> Date {
        let date = AppLog.attempt("Read creation date of \(url.lastPathComponent)") {
            try url.resourceValues(forKeys: [.creationDateKey]).creationDate
        }
        // An unreadable date sorts as the oldest copy.
        return (date ?? nil) ?? .distantPast
    }

    /// Test helper: write a placeholder file into the deleted-backups area.
    /// - Input: `name` — String, `homeDirectory` — URL, `content` — String
    /// - Output: нет
    /// - What: Test helper: write a placeholder file into the deleted-backups area.
    /// - Dependencies: `FileManager.default`
    package static func writeDeletedBackupFile(named name: String,
                                       homeDirectory: URL,
                                       content: String) throws {
        let dir = deletedBackupsDirectory(homeDirectory: homeDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try content.data(using: .utf8)?.write(to: dir.appendingPathComponent(name))
    }
}
