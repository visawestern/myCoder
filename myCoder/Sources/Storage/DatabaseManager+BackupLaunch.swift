import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: signal from the app after a successful launch.
    /// - Output: enqueues maintenance only for a verified persistent application database.
    /// - What: captures the generation before hopping off the launch thread.
    /// - Dependencies: TestRunDetector, startupReadReceipt, FileManager.
    package func scheduleMigrationBackupRetentionAfterLaunch() {
        guard !TestRunDetector.isRunningTests, !isInMemory, let receipt = startupReadReceipt else { return }
        DispatchQueue.global(qos: .utility).async {
            self.retainMigrationBackups(after: receipt, now: Date()) { url in
                #if os(macOS)
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                #else
                throw CocoaError(.featureUnsupported)
                #endif
            }
        }
    }

    /// - Input: startup generation, launch time and recoverable move operation.
    /// - Output: records the first launch for this migration or reviews expired copies.
    /// - What: skips reset, injected and degraded connections. A changed set of backups
    ///   starts a fresh grace period, even if a replacement file has an old timestamp.
    /// - Dependencies: lifecycleLock, DatabaseStartupReadVerification, MigrationBackupRetentionLogic.
    func retainMigrationBackups(after receipt: DatabaseStartupReadReceipt, now: Date,
                                trash: (URL) throws -> Void) {
        lifecycleLock.withLock {
            let file = URL(fileURLWithPath: dbPath)
            guard !isInMemory, file.lastPathComponent == MyCoderPaths.globalDatabaseFilename,
                  startupReadReceipt == receipt, let db else { return }
            let directory = file.deletingLastPathComponent()
            do {
                let inventory = try Self.migrationInventory(directory)
                guard inventory.count > 1 else { return }
                try DatabaseStartupReadVerification.verify(db, schemaVersion: Self.schemaVersion)
                guard let migrated = try db.scalar(
                    "SELECT migrated_at FROM schema_version WHERE version = ?", Self.schemaVersion
                ) as? Int64 else { return }
                let key = ([String(Self.schemaVersion), String(migrated)] + inventory.sorted(by: { $0.key < $1.key })
                    .map { "\($0.key)=\($0.value.inode),\($0.value.modified.timeIntervalSince1970),\($0.value.size)" }).joined(separator: "|")
                let launch = try Self.firstBackupLaunch(db, key: key, now: now)
                MigrationBackupRetentionLogic.prune(in: directory, now: now, verifiedLaunchAt: launch) { url in
                    guard self.startupReadReceipt == receipt,
                          let latest = inventory.max(by: { $0.value.modified < $1.value.modified })?.key,
                          latest != url.lastPathComponent else { return }
                    let current = try Self.migrationInventory(directory)
                    guard current[latest] == inventory[latest],
                          current[url.lastPathComponent] == inventory[url.lastPathComponent],
                          current.allSatisfy({ inventory[$0.key] == $0.value }),
                          MigrationBackupValidation.canRetain(directory.appendingPathComponent(latest)) else { return }
                    try trash(url)
                }
            } catch {
                AppLog.reportFailure("Verify migration backup retention", error: error)
            }
        }
    }

    private struct BackupIdentity: Equatable {
        let inode: UInt64
        let modified: Date
        let size: UInt64
    }

    /// - Input: directory of the verified global database.
    /// - Output: identities of known migration copies, throwing on incomplete metadata.
    /// - What: refuses redirected copies or companion files before recording a launch.
    /// - Dependencies: FileManager, MigrationBackupValidation.
    private static func migrationInventory(_ directory: URL) throws -> [String: BackupIdentity] {
        let fm = FileManager.default
        let files = Set(try fm.contentsOfDirectory(atPath: directory.path))
        var result: [String: BackupIdentity] = [:]
        for name in files.intersection(MigrationBackupRetentionLogic.automaticBackupNames) {
            let url = directory.appendingPathComponent(name)
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard MigrationBackupValidation.isRegularFile(url),
                  !["-wal", "-shm", "-journal"].contains(where: { files.contains(name + $0) }),
                  let inode = attrs[.systemFileNumber] as? NSNumber,
                  let modified = attrs[.modificationDate] as? Date,
                  let size = attrs[.size] as? NSNumber else { throw CocoaError(.fileReadCorruptFile) }
            result[name] = BackupIdentity(inode: inode.uint64Value, modified: modified, size: size.uint64Value)
        }
        return result
    }

    /// - Input: checked connection, inventory identity, successful launch time.
    /// - Output: first successful launch for exactly this schema and inventory.
    /// - What: uses one row per database and restarts the grace period on change or clock rollback.
    /// - Dependencies: SQLite.swift.
    private static func firstBackupLaunch(_ db: Connection, key: String, now: Date) throws -> Date {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS migration_backup_launch (
                id INTEGER PRIMARY KEY CHECK(id = 1), inventory TEXT NOT NULL, verified_at REAL NOT NULL
            )
            """)
        try db.run("""
            INSERT INTO migration_backup_launch(id, inventory, verified_at) VALUES (1, ?, ?)
            ON CONFLICT(id) DO UPDATE SET inventory = excluded.inventory, verified_at = excluded.verified_at
            WHERE inventory != excluded.inventory OR verified_at > excluded.verified_at OR verified_at <= 0
            """, key, now.timeIntervalSince1970)
        guard let epoch = try db.scalar(
            "SELECT verified_at FROM migration_backup_launch WHERE id = 1 AND inventory = ?", key
        ) as? Double, epoch.isFinite, epoch > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return Date(timeIntervalSince1970: epoch)
    }
}
