import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: exact current prepared SQLite generation.
    /// - Output: the catalog revision in a local read snapshot, or nil if stale.
    /// - What: reads only the singleton revision; no guide body, write, network or action.
    /// - Dependencies: existing catalog revision query and startup receipt.
    package func readCurrentVersionedSkillCatalogRevision(expectedGeneration: DatabaseStartupReadReceipt) throws -> Int64? {
        guard let db, preparedReceipt(for: db) == expectedGeneration else { return nil }
        var revision: Int64?
        try db.transaction(.deferred) {
            revision = try VersionedSkillSearchSQL.revision(db)
        }
        return preparedReceipt(for: db) == expectedGeneration ? revision : nil
    }
}
