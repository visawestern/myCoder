import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: the existing, unpublished v16 connection.
    /// - Output: atomically installed empty v17 registry and its migration stamp.
    /// - What: verify actual predecessor, preserve/verify its backup, then install; never infer targets.
    /// - Dependencies: exact v15/v16 schema verification and existing backup writer.
    func migrateRemoteTargetsV17(on db: Connection) throws {
        try verifyRemoteTargetPredecessor(version: 16, on: db)
        try backupDatabaseBeforeMigrationIfPossible(label: "v17", on: db)
        try installRemoteTargetSchemaAndStamp(predecessor: 16, version: 17, on: db)
    }

    /// - Input: fresh bootstrap (version zero) or already verified and backed-up v16 predecessor.
    /// - Output: both new registry and version stamp, or neither.
    /// - What: recheck predecessor under immediate transaction and avoid an unstamped partial install.
    /// - Dependencies: SQLite transaction/savepoint and existing schema_version table.
    func installRemoteTargetSchemaAndStamp(predecessor: Int, version: Int, on db: Connection) throws {
        guard (predecessor == 0 || predecessor == 16), version == 17 else {
            throw ProjectRemoteTargetStoreError.invalidSchema
        }
        try db.transaction(.immediate) {
            try verifyRemoteTargetPredecessor(version: predecessor, on: db)
            try ProjectRemoteTargetSchema.ensure(on: db)
            try db.run("INSERT INTO main.schema_version(version,migrated_at) VALUES (?,?)",
                       version, Int64(Date().timeIntervalSince1970))
            guard db.changes == 1 else { throw ProjectRemoteTargetStoreError.invalidSchema }
        }
    }

    /// - Input: exact expected predecessor stamp and caller-owned connection.
    /// - Output: verified ordinary schema and absent remote target namespace.
    /// - What: no healing or importing existing unstamped owner metadata.
    /// - Dependencies: existing v15/v16 schema verification and target registry namespace inspection.
    private func verifyRemoteTargetPredecessor(version: Int, on db: Connection) throws {
        guard try db.scalar("SELECT COALESCE(MAX(version),0) FROM main.schema_version") as? Int64 == Int64(version)
        else { throw ProjectRemoteTargetStoreError.invalidSchema }
        try OrdinaryWireLedgerSchema.verify(on: db)
        try OrdinaryCompactionArchiveSchema.verify(on: db)
        try ProjectRemoteTargetSchema.requireUninstalled(on: db)
    }
}
