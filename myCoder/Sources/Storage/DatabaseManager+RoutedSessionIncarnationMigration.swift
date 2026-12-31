import Foundation
import Dispatch
import SQLite

extension DatabaseManager {
    /// - Input: the existing unpublished v17 connection.
    /// - Output: atomic permanent-session identity install and v18 migration stamp.
    /// - What: verify the predecessor and its standalone backup before adding identity.
    /// - Dependencies: authoritative schema verifiers, backup writer and immediate transaction.
    func migrateRoutedIncarnationV18(on db: Connection) throws {
        try verifyRoutedIncarnationPredecessor(version: 17, on: db)
        try backupDatabaseBeforeMigrationIfPossible(label: "v18", on: db)
        try db.transaction(.immediate) {
            try verifyRoutedIncarnationPredecessor(version: 17, on: db)
            try RoutedSessionIncarnationSchema.installWithinMigration(on: db)
            try stampRoutedIncarnationV18(on: db)
        }
    }

    /// - Input: fresh/pre-stamp bootstrap with already installed v11–v16 schemas.
    /// - Output: both new registries and one latest schema stamp, or all rollback.
    /// - What: preserve the v17 remote registry install and add session identity in the same transaction.
    /// - Dependencies: original remote v17 schema and new permanent identity.
    func installFreshRoutedIncarnationAndStamp(on db: Connection) throws {
        try db.transaction(.immediate) {
            try verifyRoutedIncarnationPredecessor(version: 0, on: db)
            try ProjectRemoteTargetSchema.ensure(on: db)
            try RoutedSessionIncarnationSchema.installWithinMigration(on: db)
            try stampRoutedIncarnationV18(on: db)
        }
    }

    /// - Input: the numbered owner-registry migration label and existing standalone backup URL.
    /// - Output: no value; throws if the retained v16/v17 predecessor cannot be verified.
    /// - What: keep registry predecessor checks together; never overwrite a backup or touch other migration labels.
    /// - Dependencies: authoritative backup verification and the cooperative writer budget.
    func verifyRegisteredOwnerMigrationBackup(label: String, backup: URL) throws {
        if label == "v18" {
            let deadline = DispatchTime.now().uptimeNanoseconds + MigrationBackupWriter.workBudget
            guard MigrationBackupValidation.canReuseRoutedV17Predecessor(backup, deadline: deadline)
            else {
                throw DatabaseError.migrationBackupFailed(path: backup.path,
                    reason: "Pre-v18 backup is not a verified standalone v17 snapshot")
            }
        }
        if label == "v17" {
            // Verify both newly published and retained predecessors with their
            // actual v16 stamp and exact wire/archive objects before v17 DDL.
            let deadline = DispatchTime.now().uptimeNanoseconds + MigrationBackupWriter.workBudget
            guard MigrationBackupValidation.canReuseOrdinaryV16Predecessor(backup, deadline: deadline) else {
                throw DatabaseError.migrationBackupFailed(path: backup.path,
                    reason: "Pre-v17 backup is not a verified standalone v16 snapshot")
            }
        }
    }

    /// - Input: actual caller-owned unpublished schema connection and exact predecessor number.
    /// - Output: only verified required schemas and no preinstalled v18 namespace.
    /// - What: refuse stale, partial or altered earlier identity-support structures.
    /// - Dependencies: existing authoritative schema verifiers, read-only identity namespace.
    private func verifyRoutedIncarnationPredecessor(version: Int, on db: Connection) throws {
        guard version == 0 || version == 17,
              try db.scalar("SELECT COALESCE(MAX(version),0) FROM main.schema_version") as? Int64 == Int64(version)
        else { throw RoutedSessionIncarnationSchema.Failure.invalidSchema }
        try VersionedSkillCatalogSchema.verify(on: db)
        try VersionedSkillReferenceSchema.verify(on: db)
        try PersonalSkillNoteSchema.verify(on: db)
        try VersionedSkillShelfSchema.verify(on: db)
        // Use the same structural receipt as the retained read-only backup.
        guard try db.scalar(RoutedV17LibraryBackupSQL.ancillarySQL) as? Int64 == 1
        else { throw RoutedSessionIncarnationSchema.Failure.invalidSchema }
        try OrdinaryWireLedgerSchema.verify(on: db)
        try OrdinaryCompactionArchiveSchema.verify(on: db)
        if version == 0 { try ProjectRemoteTargetSchema.requireUninstalled(on: db) }
        else { try ProjectRemoteTargetSchema.verify(on: db) }
        try RoutedSessionIncarnationSchema.requireUninstalled(on: db)
    }

    /// - Input: successful installs inside the same immediate transaction.
    /// - Output: exactly one schema stamp, or an explicit rollback-worthy failure.
    /// - What: no version publication before both identity verification and real transaction commit.
    /// - Dependencies: schema_version and SQLite changes.
    private func stampRoutedIncarnationV18(on db: Connection) throws {
        try db.run("INSERT INTO main.schema_version(version,migrated_at) VALUES (?,?)",
                   18, Int64(Date().timeIntervalSince1970))
        guard db.changes == 1 else { throw RoutedSessionIncarnationSchema.Failure.invalidSchema }
    }
}
