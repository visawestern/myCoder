import Foundation
import Dispatch
import SQLite
import MyCoderCore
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

/// Writes only a verified, standalone snapshot. Does not decide whether a migration may run.
package enum MigrationBackupWriter {
    package enum Outcome: Equatable { case published, alreadyPresent }

    private enum Failure: LocalizedError {
        case unsafePath, invalidSnapshot, expired, unavailable
        case system(String, Int32)
        case sqlite(String, Int32)

        var errorDescription: String? {
            switch self {
            case .unsafePath: "Unsafe migration backup path"
            case .invalidSnapshot: "Standalone SQLite snapshot verification failed"
            case .expired: "Migration backup verification budget expired"
            case .unavailable: "SQLite snapshot capability is unavailable"
            case .system(let operation, let code): "Migration backup \(operation) failed (OS \(code))"
            case .sqlite(let operation, let code): "Migration backup \(operation) failed (SQLite \(code))"
            }
        }
    }

    /// Cooperative work limit, not an OS I/O or existing source busy-handler timeout.
    package static let workBudget: UInt64 = 5_000_000_000

    /// - Input: the migration's captured connection, its expected file, and the canonical sibling destination.
    /// - Output: published snapshot or an existing untouched destination.
    /// - What: creates a private same-directory file, verifies it, and publishes exclusively.
    /// - Dependencies: openat, SQLite online backup API, MigrationBackupValidation, linkat.
    @discardableResult
    package static func write(from source: Connection, at sourceURL: URL, to destinationURL: URL,
                              budgetNanoseconds: UInt64 = workBudget) throws -> Outcome {
        #if canImport(SQLite3) || canImport(SQLiteSwiftCSQLite)
        let budget = min(budgetNanoseconds, workBudget)
        guard budget > 0 else { throw Failure.expired }
        let deadline = DispatchTime.now().uptimeNanoseconds + budget
        let directory = destinationURL.deletingLastPathComponent().standardizedFileURL
        guard sourceURL.isFileURL, destinationURL.isFileURL,
              sourceURL.deletingLastPathComponent().standardizedFileURL.path == directory.path,
              sourceURL.standardizedFileURL.path != destinationURL.standardizedFileURL.path,
              directory.path == directory.resolvingSymlinksInPath().standardizedFileURL.path,
              !destinationURL.lastPathComponent.isEmpty else { throw Failure.unsafePath }
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw Failure.system("open directory", errno) }
        defer { _ = close(dir) }
        var directoryInfo = stat()
        guard fstat(dir, &directoryInfo) == 0, directoryInfo.st_uid == geteuid(),
              directoryInfo.st_mode & mode_t(0o022) == 0 else { throw Failure.unsafePath }
        let finalName = destinationURL.lastPathComponent
        var existing = stat()
        if fstatat(dir, finalName, &existing, AT_SYMLINK_NOFOLLOW) == 0 { return .alreadyPresent }
        guard errno == ENOENT else { throw Failure.system("check destination", errno) }
        let stage = ".mycoder-migration-\(UUID().uuidString)"
        let fd = openat(dir, stage, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw Failure.system("create staging file", errno) }
        defer {
            removeOwnStage(stage, fd: fd, directory: dir)
            _ = close(fd)
        }
        let stagedURL = directory.appendingPathComponent(stage)
        guard fchmod(fd, mode_t(0o600)) == 0 else { throw Failure.system("protect staging file", errno) }
        try createSnapshot(source: source, sourceURL: sourceURL, target: stagedURL, deadline: deadline)
        guard matchesPath(directory.path, fd: dir),
              matchesFile(stage, fd: fd, directory: dir) else { throw Failure.unsafePath }
        guard fsync(fd) == 0 else { throw Failure.system("sync staging file", errno) }
        guard MigrationBackupValidation.canPublish(stagedURL, deadline: deadline) else { throw Failure.invalidSnapshot }
        try requireTime(deadline)
        guard matchesPath(directory.path, fd: dir),
              matchesFile(stage, fd: fd, directory: dir) else { throw Failure.unsafePath }
        let published = try publishExclusive(stage, as: finalName, directory: dir)
        // A directory sync failure after the successful link cannot authorize removing the canonical backup.
        if published == .published, fsync(dir) != 0 {
            AppLog.append("⚠️ Migration backup published; directory sync was not confirmed.")
        }
        return published
        #else
        throw Failure.unavailable
        #endif
    }

    /// - Input: names of the verified staging file and destination in one pinned directory.
    /// - Output: a single atomic publication or a preserved existing destination.
    /// - What: checks canonical companion names without following links, then hard-links
    ///   the verified file exclusively. The sidecar check is not a multi-path atomic operation.
    /// - Dependencies: fstatat, linkat, errno.
    static func publishExclusive(_ staged: String, as finalName: String, directory: Int32) throws -> Outcome {
        var info = stat()
        if fstatat(directory, finalName, &info, AT_SYMLINK_NOFOLLOW) == 0 { return .alreadyPresent }
        guard errno == ENOENT else { throw Failure.system("check destination before publication", errno) }
        for suffix in ["-wal", "-shm", "-journal"] {
            if fstatat(directory, finalName + suffix, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                throw Failure.invalidSnapshot
            }
            guard errno == ENOENT else { throw Failure.system("check destination sidecar", errno) }
        }
        if linkat(directory, staged, directory, finalName, 0) == 0 { return .published }
        let code = errno
        if code == EEXIST { return .alreadyPresent }
        throw Failure.system("publish snapshot", code)
    }

    /// - Input: named stage, its owned descriptor and the pinned parent descriptor.
    /// - Output: none.
    /// - What: removes only the staging prefix created by this operation; never touches the canonical path.
    /// - Dependencies: fstat, fstatat, unlinkat.
    private static func removeOwnStage(_ name: String, fd: Int32, directory: Int32) {
        guard sameFile(name, fd: fd, directory: directory) else { return }
        for suffix in ["-journal", "-wal", "-shm", ""] {
            _ = unlinkat(directory, name + suffix, 0)
        }
    }

    /// - Input: an absolute path and an open directory descriptor.
    /// - Output: true only if the current directory name refers to the original directory inode.
    /// - What: refuses to publish via a redirected directory.
    /// - Dependencies: lstat, fstat.
    private static func matchesPath(_ path: String, fd: Int32) -> Bool {
        var expected = stat()
        var found = stat()
        return fstat(fd, &expected) == 0 && lstat(path, &found) == 0
            && expected.st_dev == found.st_dev && expected.st_ino == found.st_ino
    }

    /// - Input: stage name, staging descriptor and parent descriptor.
    /// - Output: true only for the original inode with private permissions and no other links.
    /// - What: confirms stage ownership before verification and publication.
    /// - Dependencies: sameFile, fstat.
    private static func matchesFile(_ name: String, fd: Int32, directory: Int32) -> Bool {
        var expected = stat()
        return sameFile(name, fd: fd, directory: directory) && fstat(fd, &expected) == 0
            && expected.st_mode & mode_t(0o777) == mode_t(0o600) && expected.st_nlink == 1
    }

    /// - Input: stage name and its open file/directory descriptors.
    /// - Output: true only for the current regular file with the original device and inode.
    /// - What: rechecks the stage without dereferencing symlinks.
    /// - Dependencies: fstat, fstatat.
    private static func sameFile(_ name: String, fd: Int32, directory: Int32) -> Bool {
        var expected = stat()
        var found = stat()
        return fstat(fd, &expected) == 0 && fstatat(directory, name, &found, AT_SYMLINK_NOFOLLOW) == 0
            && found.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
            && expected.st_dev == found.st_dev && expected.st_ino == found.st_ino
    }

    /// - Input: monotonic deadline.
    /// - Output: throws when the cooperative work budget has expired.
    /// - What: does not claim to interrupt SQLite or filesystem waits.
    /// - Dependencies: DispatchTime.
    private static func requireTime(_ deadline: UInt64) throws {
        guard DispatchTime.now().uptimeNanoseconds < deadline else { throw Failure.expired }
    }

    #if canImport(SQLite3) || canImport(SQLiteSwiftCSQLite)
    /// - Input: captured source, expected source path, exclusive staging URL and deadline.
    /// - Output: a closed SQLite snapshot on the private staging file or an error.
    /// - What: operates a private rollback-mode destination, without changing the source busy handler or journal.
    /// - Dependencies: SQLite C API, copyPages.
    private static func createSnapshot(source: Connection, sourceURL: URL, target: URL, deadline: UInt64) throws {
        try requireTime(deadline)
        var output: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | SQLITE_OPEN_FULLMUTEX
        let openResult = sqlite3_open_v2(MigrationBackupValidation.sqlitePath(target), &output, flags, nil)
        defer {
            if let output { _ = sqlite3_close(output) }
        }
        guard openResult == SQLITE_OK, let targetDB = output else { throw Failure.sqlite("open snapshot", openResult) }
        let busy = sqlite3_busy_timeout(targetDB, 0)
        guard busy == SQLITE_OK else { throw Failure.sqlite("configure snapshot", busy) }
        // The private staging connection is the only user of this file.
        // Keep WAL bookkeeping in memory: macOS can otherwise leave a -shm
        // file after switching a copied WAL database back to DELETE.
        let locking = sqlite3_exec(targetDB, "PRAGMA locking_mode=EXCLUSIVE", nil, nil, nil)
        guard locking == SQLITE_OK else { throw Failure.sqlite("lock private snapshot", locking) }
        try confirmRollbackMode(targetDB)
        try copyPages(source.handle, expected: sourceURL, target: targetDB, deadline: deadline)
        try requireTime(deadline)
        try confirmRollbackMode(targetDB)
        let result = sqlite3_close(targetDB)
        guard result == SQLITE_OK else { throw Failure.sqlite("close snapshot", result) }
        output = nil
    }

    /// - Input: source and target SQLite handles and the cooperative deadline.
    /// - Output: only returns after SQLite reports a complete and finalized snapshot.
    /// - What: acquires the serialized source's database mutex without waiting, copies bounded page batches,
    ///   and leaves the source's configured busy handler unchanged.
    /// - Dependencies: sqlite3_db_mutex, sqlite3_backup_init, sqlite3_backup_step, sqlite3_backup_finish.
    private static func copyPages(_ source: OpaquePointer, expected: URL, target: OpaquePointer,
                                  deadline: UInt64) throws {
        guard let lock = sqlite3_db_mutex(source), sqlite3_mutex_try(lock) == SQLITE_OK else {
            throw Failure.sqlite("acquire source", SQLITE_BUSY)
        }
        defer { sqlite3_mutex_leave(lock) }
        guard let sourceName = sqlite3_db_filename(source, "main"),
              URL(fileURLWithPath: String(cString: sourceName)).standardizedFileURL.path
                == expected.standardizedFileURL.path else { throw Failure.unsafePath }
        guard sqlite3_get_autocommit(source) != 0, sqlite3_txn_state(source, "main") == SQLITE_TXN_NONE else {
            throw Failure.sqlite("source transaction", SQLITE_BUSY)
        }
        try requireTime(deadline)
        guard let backup = sqlite3_backup_init(target, "main", source, "main") else {
            throw Failure.sqlite("start snapshot", sqlite3_errcode(target))
        }
        var step = SQLITE_OK
        while step == SQLITE_OK, DispatchTime.now().uptimeNanoseconds < deadline {
            step = sqlite3_backup_step(backup, 128)
        }
        let last = sqlite3_backup_finish(backup)
        if step == SQLITE_OK { throw Failure.expired }
        guard step == SQLITE_DONE else { throw Failure.sqlite("copy snapshot", step) }
        guard last == SQLITE_OK else { throw Failure.sqlite("finalize snapshot", last) }
        try requireTime(deadline)
    }

    /// - Input: the writable staging handle only.
    /// - Output: throws unless SQLite confirms rollback journaling and full synchronous writes.
    /// - What: normalizes the destination without changing the source or relying on a sidecar.
    /// - Dependencies: sqlite3_prepare_v2, sqlite3_step, sqlite3_finalize, sqlite3_exec.
    private static func confirmRollbackMode(_ db: OpaquePointer) throws {
        let sync = sqlite3_exec(db, "PRAGMA synchronous=FULL", nil, nil, nil)
        guard sync == SQLITE_OK else { throw Failure.sqlite("sync policy", sync) }
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(db, "PRAGMA journal_mode=DELETE", -1, &statement, nil)
        defer {
            if let statement { _ = sqlite3_finalize(statement) }
        }
        guard prepared == SQLITE_OK, let statement, sqlite3_step(statement) == SQLITE_ROW,
              let text = sqlite3_column_text(statement, 0), String(decodingCString: text, as: UTF8.self) == "delete",
              sqlite3_step(statement) == SQLITE_DONE else { throw Failure.invalidSnapshot }
    }
    #endif
}
