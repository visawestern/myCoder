import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(SQLite3)
import SQLite3
#elseif canImport(SQLiteSwiftCSQLite)
import SQLiteSwiftCSQLite
#endif

/// Conservative preflight for automatic migration backup cleanup, not a restore.
package enum MigrationBackupValidation {
    private static let maxBytes: UInt64 = 64 * 1024 * 1024
    package static let timeBudget: UInt64 = 250_000_000

    private struct FileStamp: Equatable {
        let device: UInt64
        let inode: UInt64
        let bytes: UInt64
        let modified: Int64
        let modifiedNanos: Int64
        let changed: Int64
        let changedNanos: Int64

        init(_ info: stat) {
            device = UInt64(truncatingIfNeeded: info.st_dev)
            inode = UInt64(truncatingIfNeeded: info.st_ino)
            bytes = UInt64(info.st_size)
            #if canImport(Darwin)
            modified = Int64(info.st_mtimespec.tv_sec)
            modifiedNanos = Int64(info.st_mtimespec.tv_nsec)
            changed = Int64(info.st_ctimespec.tv_sec)
            changedNanos = Int64(info.st_ctimespec.tv_nsec)
            #else
            modified = Int64(info.st_mtim.tv_sec)
            modifiedNanos = Int64(info.st_mtim.tv_nsec)
            changed = Int64(info.st_ctim.tv_sec)
            changedNanos = Int64(info.st_ctim.tv_nsec)
            #endif
        }
    }

    /// - Input: a candidate's URL.
    /// - Output: true only for an existing regular file, never a symlink.
    /// - What: avoids removing unrecognized file types during automatic cleanup.
    /// - Dependencies: lstat, regularStamp.
    package static func isRegularFile(_ url: URL) -> Bool {
        isCanonicalFilePath(url) && regularStamp(url) != nil
    }

    /// - Input: retained backup URL and cooperative verification time budget in nanoseconds.
    /// - Output: structural assurance only; unreadable, busy or over-budget files are unverified.
    /// - What: checks at most a 64 MiB rollback-mode database, with a 250 ms maximum
    ///   SQLite operation budget and no lock retries. The deadline cannot preempt blocked OS I/O.
    /// - Dependencies: readJournalHeader, hasNoSidecars, verifySQLite, regularStamp.
    package static func canRetain(_ url: URL, timeBudgetNanoseconds: UInt64 = timeBudget) -> Bool {
        let allowance = min(timeBudgetNanoseconds, timeBudget)
        guard allowance > 0 else { return false }
        let deadline = DispatchTime.now().uptimeNanoseconds + allowance
        return verifyStandalone(url, deadline: deadline, maximumBytes: maxBytes)
    }

    /// - Input: private snapshot URL and writer's cooperative deadline.
    /// - Output: whether the closed snapshot can be read standalone with the stable chat schema.
    /// - What: verifies a new snapshot without imposing the automatic cleanup size cap.
    /// - Dependencies: verifyStandalone.
    static func canPublish(_ url: URL, deadline: UInt64) -> Bool {
        verifyStandalone(url, deadline: deadline, maximumBytes: nil)
    }

    /// - Input: an already-existing canonical backup for the numbered v15 migration and cooperative deadline.
    /// - Output: structural verification of a standalone, stamped v14 SQLite snapshot with no wire namespace.
    /// - What: refuse corrupt, linked or incompatible existing destinations without modifying them.
    /// - Dependencies: verifyStandalone and the exact pre-wire schema markers.
    static func canReuseOrdinaryV14Predecessor(_ url: URL, deadline: UInt64) -> Bool {
        verifyStandalone(url, deadline: deadline, maximumBytes: nil, requireOrdinaryV14: true)
    }

    /// - Input: Existing canonical pre-v16 backup and monotonic writer deadline.
    /// - Output: True for a verified standalone v15 wire-schema predecessor, never a newer archive.
    /// - What: Same no-follow snapshot validation plus the exact v15 owner fences; no repairs or writes.
    /// - Dependencies: verifyStandalone, OrdinaryWireLedgerSchema.verifiedBackupSchemaSQL.
    static func canReuseOrdinaryV15Predecessor(_ url: URL, deadline: UInt64) -> Bool {
        verifyStandalone(url, deadline: deadline, maximumBytes: nil, requireOrdinaryV15: true)
    }

    /// - Input: Canonical pre-v17 backup and cooperative monotonic deadline.
    /// - Output: True for a verified standalone stamped v16 predecessor, without target registry.
    /// - What: verify exact wire and compaction namespaces plus original backup safeguards.
    /// - Dependencies: verifyStandalone and both authoritative ordinary schema definitions.
    static func canReuseOrdinaryV16Predecessor(_ url: URL, deadline: UInt64) -> Bool {
        verifyStandalone(url, deadline: deadline, maximumBytes: nil, requireOrdinaryV16: true)
    }

    /// - Input: canonical first pre-v18 backup and cooperative monotonic deadline.
    /// - Output: true only for a structurally verified stamped v17 predecessor, without the new namespace.
    /// - What: retain the no-follow read-only and quick-check guarantees; no repairs.
    /// - Dependencies: verified ordinary and remote-target schema definitions.
    static func canReuseRoutedV17Predecessor(_ url: URL, deadline: UInt64) -> Bool {
        verifyStandalone(url, deadline: deadline, maximumBytes: nil, requireRoutedV17: true)
    }

    /// - Input: candidate URL, monotonic deadline, optional size limit and numbered predecessor requirement.
    /// - Output: true if a complete structural check succeeds on the original file.
    /// - What: checks rollback mode, absence of sidecars and a read-only SQLite connection.
    /// - Dependencies: regularStamp, hasNoSidecars, verifySQLite.
    private static func verifyStandalone(_ url: URL, deadline: UInt64, maximumBytes: UInt64?,
                                         requireOrdinaryV14: Bool = false, requireOrdinaryV15: Bool = false,
                                         requireOrdinaryV16: Bool = false, requireRoutedV17: Bool = false) -> Bool {
        guard DispatchTime.now().uptimeNanoseconds < deadline,
              isCanonicalFilePath(url), let before = regularStamp(url),
              before.bytes >= 100, maximumBytes.map({ before.bytes <= $0 }) ?? true,
              hasNoSidecars(url), readJournalHeader(url, expecting: before),
              verifySQLite(url, deadline: deadline, requireOrdinaryV14: requireOrdinaryV14,
                           requireOrdinaryV15: requireOrdinaryV15,
                           requireOrdinaryV16: requireOrdinaryV16,
                           requireRoutedV17: requireRoutedV17) else { return false }
        return isCanonicalFilePath(url) && regularStamp(url) == before && hasNoSidecars(url)
            && DispatchTime.now().uptimeNanoseconds < deadline
    }

    /// - Input: a potential database file URL.
    /// - Output: false for paths that require following a symlink in any component.
    /// - What: skips redirected roots before attempting to open backup contents.
    /// - Dependencies: URL.resolvingSymlinksInPath.
    private static func isCanonicalFilePath(_ url: URL) -> Bool {
        url.isFileURL && url.standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// - Input: a path that will not be dereferenced if it is a symbolic link.
    /// - Output: identity, size and change timestamps for regular non-negative-size files.
    /// - What: detects replacement or modification while verifying a candidate.
    /// - Dependencies: mode_t, lstat.
    private static func regularStamp(_ url: URL) -> FileStamp? {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return lstat(path, &info)
        }
        guard result == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size >= 0 else { return nil }
        return FileStamp(info)
    }

    /// - Input: database backup URL.
    /// - Output: true only when all possible companion files are known absent.
    /// - What: refuses snapshots that could require uncheckpointed WAL or rollback recovery.
    /// - Dependencies: lstat, errno.
    private static func hasNoSidecars(_ url: URL) -> Bool {
        ["-wal", "-shm", "-journal"].allSatisfy { suffix in
            var info = stat()
            return (url.path + suffix).withCString { path in
                lstat(path, &info) == -1 && errno == ENOENT
            }
        }
    }

    /// - Input: candidate URL and previously observed file identity.
    /// - Output: true for a SQLite header in rollback mode, on the same regular file.
    /// - What: reads only the fixed header bytes through a no-follow read-only descriptor.
    /// - Dependencies: open, fstat, FileHandle.
    private static func readJournalHeader(_ url: URL, expecting stamp: FileStamp) -> Bool {
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        }
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size >= 0, FileStamp(info) == stamp else { return false }
        do {
            let header = Array(try handle.read(upToCount: 20) ?? Data())
            let signature = Array("SQLite format 3\u{0}".utf8)
            return header.count == 20 && header.starts(with: signature) && header[18] == 1 && header[19] == 1
        } catch {
            return false
        }
    }

    /// - Input: a candidate file URL already checked for redirected components.
    /// - Output: POSIX spelling for SQLite's no-follow open.
    /// - What: Foundation shortens /private/var and /private/tmp on Darwin.
    ///   Expand only these system aliases, never links inside the caller's path.
    /// - Dependencies: Darwin system directories, FileManager.
    static func sqlitePath(_ url: URL) -> String {
        let path = url.path
        #if canImport(Darwin)
        for alias in ["/var", "/tmp"] where path.hasPrefix(alias + "/") {
            do {
                let destination = try FileManager.default.destinationOfSymbolicLink(atPath: alias)
                if destination == "private" + alias || destination == "/private" + alias {
                    return "/private" + path
                }
            } catch {
                return path
            }
        }
        #endif
        return path
    }

    /// - Input: checked rollback-mode database URL, monotonic deadline and optional v14 predecessor requirement.
    /// - Output: true only for a quick-check-clean database with the known pre-v7/v8/v9 chat tables.
    /// - What: uses a no-follow read-only connection; never checkpoints, repairs or migrates.
    /// - Dependencies: SQLite C API, DispatchTime, readScalar.
    private static func verifySQLite(_ url: URL, deadline: UInt64, requireOrdinaryV14: Bool,
                                     requireOrdinaryV15: Bool, requireOrdinaryV16: Bool,
                                     requireRoutedV17: Bool) -> Bool {
        #if canImport(SQLite3) || canImport(SQLiteSwiftCSQLite)
        guard DispatchTime.now().uptimeNanoseconds < deadline else { return false }
        var db: OpaquePointer?
        let status = sqlitePath(url).withCString { path in
            return sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
        }
        defer { if let db { _ = sqlite3_close(db) } }
        guard status == SQLITE_OK, let db, sqlite3_busy_timeout(db, 0) == SQLITE_OK else { return false }
        var stop = deadline
        return withUnsafeMutablePointer(to: &stop) { limit in
            sqlite3_progress_handler(db, 1_000, { raw in
                guard let raw else { return 1 }
                let limit = raw.assumingMemoryBound(to: UInt64.self).pointee
                return DispatchTime.now().uptimeNanoseconds >= limit ? 1 : 0
            }, limit)
            defer { sqlite3_progress_handler(db, 0, nil, nil) }
            guard sqlite3_exec(db, "PRAGMA temp_store = MEMORY", nil, nil, nil) == SQLITE_OK,
                  hasLegacyChatSchema(db) else { return false }
            if requireOrdinaryV14 {
                guard readScalar(db, "SELECT COALESCE(MAX(version),0) FROM schema_version") == "14",
                      readScalar(db, "SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'ordinary_wire_*'") == "0"
                else { return false }
            }
            if requireOrdinaryV15 {
                guard readScalar(db, "SELECT COALESCE(MAX(version),0) FROM schema_version") == "15",
                      readScalar(db, "SELECT COUNT(*) FROM main.sqlite_schema WHERE name GLOB 'ordinary_compaction_*'") == "0"
                else { return false }
                do {
                    guard readScalar(db, try OrdinaryWireLedgerSchema.verifiedBackupSchemaSQL()) == "1"
                    else { return false }
                } catch { return false }
            }
            if requireOrdinaryV16, !matchesOrdinaryV16Predecessor(db) { return false }
            if requireRoutedV17, !matchesRoutedV17Predecessor(db) { return false }
            return readScalar(db, "PRAGMA quick_check(1)") == "ok"
        }
        #else
        return false
        #endif
    }

    #if canImport(SQLite3) || canImport(SQLiteSwiftCSQLite)
    /// - Input: existing no-follow read-only SQLite backup connection.
    /// - Output: true only for the exact v16 remote-registry predecessor.
    /// - What: reject wrong stamps, altered ordinary objects, or any preinstalled remote registry.
    /// - Dependencies: readScalar and authoritative wire/archive definitions.
    private static func matchesOrdinaryV16Predecessor(_ db: OpaquePointer) -> Bool {
        guard readScalar(db, "SELECT COALESCE(MAX(version),0) FROM schema_version") == "16",
              readScalar(db, "SELECT COUNT(*) FROM main.sqlite_schema WHERE name='project_remote_target' OR name GLOB 'project_remote_target_*'") == "0"
        else { return false }
        do {
            let wireSQL = try OrdinaryWireLedgerSchema.verifiedBackupSchemaSQL()
            let archiveSQL = try OrdinaryCompactionArchiveSchema.verifiedBackupSchemaSQL()
            return readScalar(db, wireSQL) == "1" && readScalar(db, archiveSQL) == "1"
        } catch { return false }
    }

    /// - Input: same no-follow read-only SQLite backup connection.
    /// - Output: true only when the exact v17 owner registry exists and v18 identity is absent.
    /// - What: reject a wrong stamp, weakened owner definitions, or preinstalled new identity namespace.
    /// - Dependencies: existing authoritative wire/archive/remote schema validators.
    private static func matchesRoutedV17Predecessor(_ db: OpaquePointer) -> Bool {
        guard readScalar(db, "SELECT COALESCE(MAX(version),0) FROM schema_version") == "17",
              readScalar(db, "SELECT COUNT(*) FROM main.sqlite_schema WHERE name='routed_session_incarnation' OR name GLOB 'routed_session_incarnation_*'") == "0"
        else { return false }
        do {
            let wireSQL = try OrdinaryWireLedgerSchema.verifiedBackupSchemaSQL()
            let archiveSQL = try OrdinaryCompactionArchiveSchema.verifiedBackupSchemaSQL()
            return readScalar(db, wireSQL) == "1" && readScalar(db, archiveSQL) == "1"
                && readScalar(db, ProjectRemoteTargetSchema.verifiedBackupSchemaSQL()) == "1"
                && readScalar(db, VersionedSkillCatalogSchema.verifiedBackupStructureSQL()) == "1"
                && readScalar(db, VersionedSkillReferenceSchema.verifiedBackupStructureSQL()) == "1"
                && readScalar(db, RoutedV17LibraryBackupSQL.ancillarySQL) == "1"
        } catch { return false }
    }

    /// - Input: read-only candidate connection.
    /// - Output: whether the initial chat tables and their stable columns exist.
    /// - What: checks original names, declared types and primary keys without reading rows;
    ///   the fields added by migrations v7–v9 are deliberately not required.
    /// - Dependencies: sqlite_schema, pragma_table_info, readScalar.
    private static func hasLegacyChatSchema(_ db: OpaquePointer) -> Bool {
        let tables = """
            SELECT COUNT(*) FROM sqlite_schema
            WHERE type = 'table' AND name IN ('sessions', 'messages')
            """
        let sessions = """
            SELECT COUNT(*) FROM pragma_table_info('sessions')
            WHERE (name = 'id' AND upper(type) = 'TEXT' AND pk = 1)
               OR (name IN ('project_id', 'title', 'directory') AND upper(type) = 'TEXT')
               OR (name IN ('created_at', 'updated_at') AND upper(type) = 'INTEGER')
            """
        let messages = """
            SELECT COUNT(*) FROM pragma_table_info('messages')
            WHERE (name = 'id' AND upper(type) = 'TEXT' AND pk = 1)
               OR (name IN ('session_id', 'role', 'content') AND upper(type) = 'TEXT')
               OR (name = 'created_at' AND upper(type) = 'INTEGER')
            """
        return readScalar(db, tables) == "2"
            && readScalar(db, sessions) == "6" && readScalar(db, messages) == "5"
    }

    /// - Input: read-only SQLite connection and constant query.
    /// - Output: the only scalar result, or nil on lock, interruption or error.
    /// - What: fails closed when no complete verified result is returned.
    /// - Dependencies: sqlite3_prepare_v2, sqlite3_step, sqlite3_finalize.
    private static func readScalar(_ db: OpaquePointer, _ query: String) -> String? {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(db, query, -1, &statement, nil)
        defer { if let statement { _ = sqlite3_finalize(statement) } }
        guard status == SQLITE_OK, let statement,
              sqlite3_step(statement) == SQLITE_ROW,
              let text = sqlite3_column_text(statement, 0) else { return nil }
        let result = String(decodingCString: text, as: UTF8.self)
        return sqlite3_step(statement) == SQLITE_DONE ? result : nil
    }
    #endif
}
