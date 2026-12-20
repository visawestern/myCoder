import Foundation
import SQLite
import MyCoderCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(SQLiteSwiftCSQLite)
import SQLiteSwiftCSQLite
#endif

/// Result of the bounded project-open database probe.
package enum ProjectOpenIntegrityResult: Equatable {
    case ok
    /// The file header or SQLite explicitly indicates corruption.
    case corrupt(String)
    /// The probe could not finish; this is not a restore recommendation.
    case unverified(String)
}

/// Presented when a project's database fails its open-time integrity check.
/// Identifiable so SwiftUI can drive an `.alert(item:)` offer to restore.
package struct ProjectIntegrityAlert: Identifiable, Equatable, Sendable {
    package let id = UUID()
    package let projectPath: String
    package let message: String
    private let homeDirectory: URL
    private let selection: UUID

    package init(projectPath: String, homeDirectory: URL, selection: UUID, message: String) {
        self.projectPath = projectPath
        self.homeDirectory = homeDirectory
        self.selection = selection
        self.message = message
    }

    /// - Input: current selection token and the caller's explicitly invoked restore operation.
    /// - Output: result of the scoped operation, or nil for a stale offer.
    /// - What: a late confirmation cannot use a different owner or replace data after switching projects.
    /// - Dependencies: the immutable offer's captured paths.
    package func restoreIfCurrent(
        _ currentSelection: UUID, using operation: (String, URL) throws -> URL?
    ) rethrows -> URL? {
        guard selection == currentSelection else { return nil }
        return try operation(projectPath, homeDirectory)
    }

    /// - Input: current window selection token.
    /// - Output: whether this offer belongs to that selection.
    /// - What: compares generations, not just paths (A → B → A is a new selection).
    /// - Dependencies: UUID.
    package func isCurrent(_ currentSelection: UUID) -> Bool { selection == currentSelection }
}

/// Project-open readability probe and separately requested restore (E04).
/// All project namespaces use the same global database. The open probe checks
/// format and SQLite schema readability, not integrity of every table.
/// Restoration, when requested separately, replaces only a project namespace.
package enum ProjectOpenIntegrity {

    /// - Input: selected project and the home that holds the shared database.
    /// - Output: readable (including missing/empty), corrupt, or unverified.
    /// - What: checks the file header and one schema row; no data scan or repair.
    /// - Dependencies: `ProjectDatabaseManager.currentDatabaseURL`, `verifyReadableSchema`.
    package static func checkOnOpen(
        projectPath: String,
        homeDirectory: URL
    ) -> ProjectOpenIntegrityResult {
        let dbURL = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: homeDirectory)
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return .ok }
        // A 0-byte file is "not yet created", not corruption.
        guard let size = fileSize(dbURL), size > 0 else { return .ok }
        // Preserve the cheap format check before opening SQLite. A missing
        // or zero-byte file is handled above, not treated as corruption.
        do {
            guard try hasSQLiteMagic(at: dbURL) else { return .corrupt("not a SQLite database file") }
        } catch {
            return .unverified("SQLite header read: \(error)")
        }

        var operation = "SQLite open"
        do {
            let connection = try Connection(dbURL.path, readonly: true)
            operation = "SQLite schema read"
            try ProjectDatabaseManager.verifyReadableSchema(on: connection)
            return .ok
        } catch {
            return probeIssue(error, operation: operation)
        }
    }

    /// - Input: a failed open or schema read and the attempted operation.
    /// - Output: corruption only on explicit SQLite corruption/format codes.
    /// - What: a busy lock, permission error or other transient failure never offers a restore.
    /// - Dependencies: SQLite result codes.
    private static func probeIssue(_ error: Error, operation: String) -> ProjectOpenIntegrityResult {
        let message = "\(operation): \(error)"
        guard let result = error as? SQLite.Result else { return .unverified(message) }
        let code: Int32
        switch result {
        case let .error(_, value, _), let .extendedError(_, value, _): code = value
        }
        let primary = code & 0xFF
        return primary == SQLITE_CORRUPT || primary == SQLITE_NOTADB ? .corrupt(message) : .unverified(message)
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
    private static func hasSQLiteMagic(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer {
            AppLog.attempt("Close \(url.lastPathComponent) after the header check") { try handle.close() }
        }
        guard let header = try handle.read(upToCount: 16) else { return false }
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
        ProjectDatabaseManager.evictProject(projectPath: projectPath, homeDirectory: homeDirectory)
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
