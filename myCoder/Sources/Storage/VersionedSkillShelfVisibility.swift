import Foundation
import SQLite

/// A browsing preference, never a reviewed head, tool permission, or prompt input.
package struct VersionedSkillShelfSnapshot: Equatable, Sendable {
    let epoch: UUID
    let revision: Int64
}

package enum VersionedSkillShelfError: Error, Equatable {
    case unavailable, staleSelection
}

enum VersionedSkillShelfSchema {
    /// - Input: one schema preparation connection.
    /// - Output: independent visibility rows and a first visit epoch.
    /// - What: stores only user shelf preferences, never changes reviewed rows.
    /// - Dependencies: SQLite and exact guide IDs.
    static func ensure(on db: Connection) throws {
        try db.savepoint("skill_shelf_schema") {
            let count = try db.scalar("""
                SELECT COUNT(*) FROM main.sqlite_schema WHERE type='table'
                AND name IN ('versioned_skill_shelf_state','versioned_skill_shelf_hidden')
                """) as? Int64
            guard count == 0 || count == 2 else { throw VersionedSkillShelfError.unavailable }
            if count == 2 {
                try verify(on: db)
                return
            }
            try create(on: db)
            try verify(on: db)
        }
    }

    /// - Input: an empty namespace within the shelf schema savepoint.
    /// - Output: two new shelf-only tables with a single fresh epoch.
    /// - What: never repairs a missing existing epoch by reauthorizing stale receipts.
    /// - Dependencies: independent shelf schema and the caller's transaction.
    private static func create(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE main.versioned_skill_shelf_state (
                id INTEGER PRIMARY KEY CHECK(id=1),
                epoch TEXT NOT NULL CHECK(typeof(epoch)='text' AND length(CAST(epoch AS BLOB))=36),
                revision INTEGER NOT NULL CHECK(typeof(revision)='integer' AND revision>=0)
            )
            """)
        try db.execute("""
            CREATE TABLE main.versioned_skill_shelf_hidden (
                guide_id TEXT PRIMARY KEY NOT NULL COLLATE BINARY
                    CHECK(typeof(guide_id)='text' AND length(CAST(guide_id AS BLOB)) BETWEEN 1 AND 1024)
            ) WITHOUT ROWID
            """)
        try db.run("INSERT INTO main.versioned_skill_shelf_state(id,epoch,revision) VALUES (1,?,0)",
                   UUID().uuidString)
    }

    /// - Input: an actual SQLite read snapshot.
    /// - Output: the non-reusable browsing epoch and current preference revision.
    /// - What: reset cannot recycle old hide/restore receipts even on the same connection.
    /// - Dependencies: exact UUID representation and integer revision.
    static func read(on db: Connection) throws -> VersionedSkillShelfSnapshot? {
        let raw = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT CAST(epoch AS BLOB),revision FROM main.versioned_skill_shelf_state WHERE id=1 LIMIT 1
            """))
        guard let row = raw.first, row.count == 2, let literal = VersionedSkillSearchSQL.text(row[0]),
              let epoch = UUID(uuidString: literal), epoch.uuidString.utf8.elementsEqual(literal.utf8),
              let revision = row[1] as? Int64, revision >= 0 else { return nil }
        return .init(epoch: epoch, revision: revision)
    }

    /// - Input: storage startup verification connection.
    /// - Output: shelf preference structures present, without loading any hidden guide.
    /// - What: does not examine reviewed edition bodies.
    /// - Dependencies: schema epoch and bounded metadata projections.
    static func verify(on db: Connection) throws {
        guard try read(on: db) != nil else { throw VersionedSkillShelfError.unavailable }
        _ = try SQLiteSafeQuery.rows(db.prepare("SELECT guide_id FROM main.versioned_skill_shelf_hidden LIMIT 0"))
    }
}

extension DatabaseManager {
    /// - Input: explicit Hide/Restore of one exact current card from a bounded shelf page.
    /// - Output: the reversible personal preference changes only on a current receipt.
    /// - What: no reviewed head/body/index change and no active selection or tool effect.
    /// - Dependencies: exact shelf epoch/revision, catalog revision and prepared generation.
    package func setVersionedSkillHiddenInShelf(_ hidden: Bool, selected: VersionedSkillSearchHit,
                                               page: VersionedSkillSearchPage) throws {
        guard let shelf = page.shelfSnapshot, shelf.revision < Int64.max,
              page.query.shelfVisibility == (hidden ? .visible : .hidden),
              page.hits.contains(where: {
                  Self.exactShelfRow($0, selected)
              }) else { throw VersionedSkillShelfError.staleSelection }
        try lifecycleLock.withLock {
            guard let db, preparedReceipt(for: db) == page.generation else { throw VersionedSkillShelfError.unavailable }
            try db.transaction(.immediate) {
                guard try VersionedSkillShelfSchema.read(on: db) == shelf,
                      try VersionedSkillSearchSQL.revision(db) == page.catalogRevision,
                      try Self.hasExactShelfHead(selected, db: db) else { throw VersionedSkillShelfError.staleSelection }
                try Self.writeShelfVisibility(hidden, guideID: selected.guideID, shelf: shelf, db: db)
                guard preparedReceipt(for: db) == page.generation else { throw VersionedSkillShelfError.unavailable }
            }
        }
    }

    /// - Input: a metadata row from the page and the explicitly selected candidate.
    /// - Output: whether the complete immutable identity is byte-exact.
    /// - What: normalized Swift equality must not conflate distinct SQLite identifiers.
    /// - Dependencies: exact UTF-8 provenance and integer edition identity.
    private static func exactShelfRow(_ lhs: VersionedSkillSearchHit, _ rhs: VersionedSkillSearchHit) -> Bool {
        lhs.isCurrent && rhs.isCurrent && lhs.editionID == rhs.editionID
            && lhs.guideID.utf8.elementsEqual(rhs.guideID.utf8)
            && lhs.versionLabel.utf8.elementsEqual(rhs.versionLabel.utf8)
            && lhs.sourceOrigin.utf8.elementsEqual(rhs.sourceOrigin.utf8)
            && lhs.sourceLocator.utf8.elementsEqual(rhs.sourceLocator.utf8)
            && lhs.sourceRevision.utf8.elementsEqual(rhs.sourceRevision.utf8)
            && lhs.bodySHA256 == rhs.bodySHA256
    }

    /// - Input: the provenance archived in the actually presented current metadata row.
    /// - Output: true only for the same exact current head and immutable origin.
    /// - What: does not open any stored document, URI or file.
    /// - Dependencies: binary comparison and existing head identity.
    private static func hasExactShelfHead(_ selected: VersionedSkillSearchHit, db: Connection) throws -> Bool {
        try db.scalar("""
            SELECT 1 FROM main.versioned_skill_head h JOIN main.versioned_skill_edition e ON h.edition_id=e.edition_id
            WHERE h.guide_id=? COLLATE BINARY AND e.guide_id=h.guide_id COLLATE BINARY AND e.edition_id=?
            AND e.source_origin=? COLLATE BINARY AND e.source_locator=? COLLATE BINARY
            AND e.source_revision=? COLLATE BINARY AND e.version_label=? COLLATE BINARY
            AND e.body_sha256 IS ? COLLATE BINARY LIMIT 1
            """, selected.guideID, selected.editionID, selected.sourceOrigin, selected.sourceLocator,
                 selected.sourceRevision, selected.versionLabel, selected.bodySHA256) as? Int64 == 1
    }

    /// - Input: one explicit desired visibility and exact preference snapshot.
    /// - Output: atomic visibility update and shelf-only revision bump.
    /// - What: never deletes or modifies a guide; stale idempotent replays are refused.
    /// - Dependencies: private shelf tables and the caller's exact write transaction.
    private static func writeShelfVisibility(_ hidden: Bool, guideID: String, shelf: VersionedSkillShelfSnapshot,
                                             db: Connection) throws {
        if hidden {
            try db.run("INSERT OR IGNORE INTO main.versioned_skill_shelf_hidden(guide_id) VALUES (?)", guideID)
        } else {
            try db.run("DELETE FROM main.versioned_skill_shelf_hidden WHERE guide_id=? COLLATE BINARY", guideID)
        }
        guard db.changes == 1 else { throw VersionedSkillShelfError.staleSelection }
        try db.run("""
            UPDATE main.versioned_skill_shelf_state SET revision=revision+1
            WHERE id=1 AND epoch=? COLLATE BINARY AND revision=?
            """, shelf.epoch.uuidString, shelf.revision)
        guard db.changes == 1 else { throw VersionedSkillShelfError.staleSelection }
    }
}
