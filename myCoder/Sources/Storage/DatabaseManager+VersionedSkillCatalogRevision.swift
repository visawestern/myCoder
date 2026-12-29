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

    /// - Input: exact prepared generation and the completed default page's catalog revision.
    /// - Output: true only when the bound snapshot contains no stored guide or edition rows.
    /// - What: a hidden/unselected guide can leave a page empty; this probe never reads bodies.
    /// - Dependencies: SQLite existence probes and catalog revision receipt.
    package func versionedSkillCatalogIsEmpty(expectedGeneration: DatabaseStartupReadReceipt,
                                               expectedRevision: Int64) throws -> Bool {
        guard expectedRevision >= 0, let db, preparedReceipt(for: db) == expectedGeneration else { return false }
        var empty = false
        try db.transaction(.deferred) {
            guard try VersionedSkillSearchSQL.revision(db) == expectedRevision else { return }
            empty = try db.scalar("""
                SELECT 1 WHERE NOT EXISTS(SELECT 1 FROM main.versioned_skill_guide)
                  AND NOT EXISTS(SELECT 1 FROM main.versioned_skill_edition)
                """) as? Int64 == 1
        }
        guard empty, preparedReceipt(for: db) == expectedGeneration else { return false }
        return try VersionedSkillSearchSQL.revision(db) == expectedRevision
    }
}
