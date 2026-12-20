import Foundation
import SQLite
import MyCoderCore

/// Result of an open-time integrity check (plan Раздел 8 п.48).
package enum ProjectOpenIntegrityResult: Equatable {
    case ok
    /// The database file exists but could not be read/validated.
    case corrupt(String)
}

/// Presented when a project's database fails its open-time integrity check.
/// Identifiable so SwiftUI can drive an `.alert(item:)` offer to restore.
package struct ProjectIntegrityAlert: Identifiable, Equatable {
    package let id = UUID()
    package let projectPath: String
    package let message: String
    package init(projectPath: String, message: String) {
        self.projectPath = projectPath
        self.message = message
    }
}

/// Open-time integrity checking + restore-from-backup (E04, plan Раздел 8 п.48).
/// Runs on every project open: a corrupted database must be detected at open
/// time (not silently crash or serve stale data), and the newest auto backup
/// must be offered for restore. Директива 2026-11-14: БАЗА ОДНА — данные
/// всех проектов живут в единой глобальной базе, поэтому проверка
/// целостности относится к этому файлу, а восстановление заменяет namespace
/// проекта из бэкапа. Foundation-only + реальный SQLite, полностью
/// тестируемо на временных каталогах.
package enum ProjectOpenIntegrity {

    /// Verifies the single global database at open time. A missing database
    /// file is NOT corruption (first open creates it). When the file exists
    /// but cannot be opened/validated, `.corrupt` carries the underlying reason.
    ///
    /// Вход: путь проекта, homeDirectory.
    /// Выход: `.ok` или `.corrupt(...)`.
    /// Зависимости: `ProjectDatabaseManager.currentDatabaseURL`,
    /// `ProjectDatabaseManager.integrityQuickCheck`.
    /// - Input: `projectPath` — String, `homeDirectory` — URL
    /// - Output: ProjectOpenIntegrityResult
    /// - What: Verifies the single global database at open time. A missing database file is NOT corruption (first open creates it). When the file exists but cannot be opened/validated, `.corrupt` carries the underlying reason.
    /// - Dependencies: `FileManager.default`, `ProjectOpenIntegrityResult`, `ProjectDatabaseManager.currentDatabaseURL`, `SQLite`, `Connection`, `ProjectDatabaseManager.integrityQuickCheck`
    package static func checkOnOpen(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ProjectOpenIntegrityResult {
        let dbURL = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return .ok }
        // A 0-byte file is "not yet created", not corruption.
        guard let size = fileSize(dbURL), size > 0 else { return .ok }
        // Header check: a valid SQLite db starts with the 16-byte magic
        // "SQLite format 3\0". A non-empty file without the magic (garbage,
        // truncated, wrong format) is corrupt. This is exactly how SQLite
        // detects SQLITE_NOTADB, but done by reading the file directly —
        // deterministically and pool-state-free — because a read-only
        // `Connection` on a short/garbage file can mask it as an "empty" db
        // and report a clean integrity check.
        guard hasSQLiteMagic(at: dbURL) else { return .corrupt("not a SQLite database file") }
        do {
            let connection = try Connection(dbURL.path, readonly: true)
            let corruption = try ProjectDatabaseManager.integrityQuickCheck(on: connection)
            return corruption == nil ? .ok : .corrupt(corruption!)
        } catch {
            return .corrupt(error.localizedDescription)
        }
    }

    /// On-disk size of `url`, or nil when unreadable.
    /// - Input: `url` — URL
    /// - Output: UInt64?
    /// - What: On-disk size of `url`, or nil when unreadable.
    /// - Dependencies: `UInt64`, `FileManager.default`
    private static func fileSize(_ url: URL) -> UInt64? {
        guard let attrs = AppLog.attempt("Read size of \(url.lastPathComponent)", {
            try FileManager.default.attributesOfItem(atPath: url.path)
        }) else { return nil }
        return attrs[.size] as? UInt64
    }

    /// `true` iff the first 16 bytes of `url` equal the SQLite magic header
    /// (`"SQLite format 3\0"`). The cheapest correct corruption signal.
    /// - Input: `url` — URL
    /// - Output: Bool
    /// - What: `true` iff the first 16 bytes of `url` equal the SQLite magic header (`"SQLite format 3\0"`). The cheapest correct corruption signal.
    /// - Dependencies: `FileHandle`, `UInt8`
    private static func hasSQLiteMagic(at url: URL) -> Bool {
        guard let handle = AppLog.attempt("Open \(url.lastPathComponent) for header check", {
            try FileHandle(forReadingFrom: url)
        }) else { return false }
        defer {
            AppLog.attempt("Close \(url.lastPathComponent) after the header check") { try handle.close() }
        }
        guard let header = AppLog.attempt("Read header of \(url.lastPathComponent)", {
            try handle.read(upToCount: 16)
        }) ?? nil else { return false }
        let magic: [UInt8] = [
            0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66,
            0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00
        ]
        return Array(header) == magic
    }

    /// Restores the newest auto-backup over the (corrupt) data of the project:
    /// the project's namespace in the single global database is replaced from
    /// the backup file. Drops the pooled connection first so the restored
    /// state is read fresh. Returns the backup URL, or nil when no backup exists.
    ///
    /// Вход: путь проекта, homeDirectory.
    /// Выход: URL бэкапа или nil.
    /// Зависимости: `ProjectDatabaseManager.manager(forProjectPath:homeDirectory:)`,
    /// `ProjectNamespaceTransfer.replace`.
    @discardableResult
    /// - Input: `projectPath` — String, `homeDirectory` — URL
    /// - Output: URL?
    /// - What: Restores the newest auto-backup over the (corrupt) data of the project: the project's namespace in the single global database is replaced from the backup file. Drops the pooled connection first so the restored state is read fresh. Returns the backup URL, or nil when no backup exists.
    /// - Dependencies: `FileManager.default`, `ProjectDatabaseManager.evictProject`, `ProjectAutoBackupLogic.listBackups`, `ProjectDatabaseManager.manager`, `ProjectNamespaceTransfer.replace`
    package static func restoreLatestBackup(
        projectPath: String,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL? {
        ProjectDatabaseManager.evictProject(projectPath: projectPath)
        guard let newest = try ProjectAutoBackupLogic.listBackups(
            projectPath: projectPath,
            homeDirectory: homeDirectory
        ).first else {
            return nil
        }
        let manager = try ProjectDatabaseManager.manager(
            forProjectPath: projectPath,
            homeDirectory: homeDirectory
        )
        try ProjectNamespaceTransfer.replace(from: newest, into: manager)
        return newest
    }
}
