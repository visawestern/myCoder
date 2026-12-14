import Foundation
import SQLite
import MyCoderCore

extension ProjectDatabaseManager {
    // MARK: - Stable Project Identity (survives folder rename/move)

    /// A UUID minted once, the first time this project's database is
    /// created, and never changed afterwards. Stored inside the project's
    /// own database file (not just in the global registry) so that if the
    /// project folder is later moved or renamed, the orphaned `.mycoder`
    /// directory can still be matched back to its registry entry by this id
    /// rather than by path alone.
    package func ensureStableProjectId() throws {
        if try db.pluck(projectMetadata.filter(projectMetadataKey == "stable_id")) != nil {
            return
        }
        try db.run(projectMetadata.insert(
            projectMetadataKey <- "stable_id",
            projectMetadataValue <- UUID().uuidString
        ))
    }

    package func stableProjectId() throws -> String {
        guard let row = try db.pluck(projectMetadata.filter(projectMetadataKey == "stable_id")) else {
            throw ProjectDatabaseError.notInitialized
        }
        return row[projectMetadataValue]
    }

    /// Read/write the project-scoped key-value store. Used by the spec wizard
    /// so its draft survives app restarts without a separate global store.
    package func metadataValue(forKey key: String) throws -> String? {
        touch()
        guard let row = try db.pluck(projectMetadata.filter(projectMetadataKey == key)) else {
            return nil
        }
        return row[projectMetadataValue]
    }

    package func setMetadataValue(_ value: String, forKey key: String) throws {
        touch()
        try db.run(projectMetadata.insert(or: .replace,
                                          projectMetadataKey <- key,
                                          projectMetadataValue <- value))
    }

    /// Spec wizard storage shares this project's connection but owns its own
    /// table boundary (inside the project's namespace). Keeping `db` private
    /// means callers cannot bypass the append-only rules implemented by the
    /// store.
    package func makeSpecStore() -> ProjectSpecStore {
        touch()
        return ProjectSpecStore(db: db, prefix: tablePrefix)
    }

    /// Project memory lives in the same database as sessions and the spec
    /// wizard. The table is created on first use, so an existing project
    /// database gains it without a migration step.
    package func makeMemoryStore() throws -> ProjectMemoryStore {
        touch()
        try ProjectMemoryStore.createSchema(db, prefix: tablePrefix)
        return ProjectMemoryStore(db: db, prefix: tablePrefix)
    }

    /// The task ledger is one row per session in the same project database.
    package func makeLedgerStore() throws -> TaskLedgerStore {
        touch()
        try TaskLedgerStore.createSchema(db, prefix: tablePrefix)
        return TaskLedgerStore(db: db, prefix: tablePrefix)
    }
}
