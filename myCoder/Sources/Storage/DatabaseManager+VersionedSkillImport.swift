import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: explicitly approved, already supplied editions and prepared database generation.
    /// - Output: one committed receipt per edition in input order, or a rolled-back error.
    /// - What: atomically insert immutable guide records; duplicates do not replace evidence.
    ///   No network/filesystem discovery, installation, execution, or settings writes.
    /// - Dependencies: shared schema/identity checks, SQLite immediate transaction, lifecycle lock.
    package func importReviewedSkillEditions(
        _ editions: [VersionedSkillImportEdition], expectedGeneration: DatabaseStartupReadReceipt,
        importedAt: Date = Date()
    ) throws -> [VersionedSkillImportReceipt] {
        let validated = try Self.validateSkillImport(editions, importedAt: importedAt)
        return try lifecycleLock.withLock {
            guard let connection = db, preparedReceipt(for: connection) == expectedGeneration else {
                throw VersionedSkillImportError.staleGeneration
            }
            var receipts: [VersionedSkillImportReceipt] = []
            try connection.transaction(.immediate) {
                var newGuideIDs = Set<Data>()
                for edition in validated {
                    receipts.append(try Self.importSkillEdition(on: connection, edition, date: importedAt,
                                                               newGuideIDs: &newGuideIDs))
                }
                guard preparedReceipt(for: connection) == expectedGeneration else {
                    throw VersionedSkillImportError.staleGeneration
                }
            }
            return receipts
        }
    }

    /// - Input: one bounded local batch and supplied import timestamp.
    /// - Output: validated bound data before any transaction is opened.
    /// - What: reject the entire batch when any edition or total material size is invalid.
    /// - Dependencies: validated edition and shared timestamp validation.
    private static func validateSkillImport(_ editions: [VersionedSkillImportEdition], importedAt: Date)
        throws -> [ValidatedSkillImportEdition] {
        guard (1...128).contains(editions.count), VersionedSkillCatalogIdentity.validTimestamp(importedAt) else {
            throw VersionedSkillImportError.invalidBatch
        }
        var totalBytes = 0
        var result: [ValidatedSkillImportEdition] = []
        for (index, edition) in editions.enumerated() {
            guard let validated = ValidatedSkillImportEdition(edition) else {
                throw VersionedSkillImportError.invalidEdition(index: index)
            }
            totalBytes += validated.body?.count ?? 0
            guard totalBytes <= 8 * 1_024 * 1_024 else { throw VersionedSkillImportError.invalidBatch }
            result.append(validated)
        }
        return result
    }

    /// - Input: exact validated edition in the caller's open transaction.
    /// - Output: existing identical or newly committed edition and head result.
    /// - What: collisions by either source revision or guide/version fail closed; no REPLACE/UPDATE of editions.
    /// - Dependencies: exact identity queries, body deduplication, explicit head CAS.
    private static func importSkillEdition(on connection: Connection, _ edition: ValidatedSkillImportEdition,
                                           date: Date, newGuideIDs: inout Set<Data>) throws -> VersionedSkillImportReceipt {
        let collisions = try conflictingSkillEditionIDs(connection, edition)
        let id: Int64
        let disposition: VersionedSkillImportReceipt.Disposition
        if collisions.isEmpty {
            if try ensureSkillGuide(on: connection, id: edition.input.guideID, date: date) {
                newGuideIDs.insert(Data(edition.input.guideID.utf8))
            }
            try ensureSkillBody(on: connection, edition, allowInsert: true)
            try connection.run("""
                INSERT INTO main.versioned_skill_edition(
                  guide_id,version_label,source_origin,source_locator,source_revision,license_id,
                  license_notice,author_declared,name,summary,category,tags,stack,declared_requirements,body_sha256,imported_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, edition.bindings + [date.timeIntervalSince1970])
            guard connection.changes == 1, let stored = try exactSkillEditionID(connection, edition) else {
                throw VersionedSkillImportError.writeFailed
            }
            id = stored
            disposition = .inserted
        } else {
            guard collisions.count == 1, let stored = try exactSkillEditionID(connection, edition),
                  collisions[0] == stored else { throw VersionedSkillImportError.identityConflict }
            try ensureSkillBody(on: connection, edition, allowInsert: false)
            id = stored
            disposition = .alreadyPresent
        }
        let head = try chooseSkillHead(on: connection, guideID: edition.input.guideID, editionID: id,
                                       choice: edition.input.head, disposition: disposition,
                                       newGuide: newGuideIDs.contains(Data(edition.input.guideID.utf8)))
        return .init(editionID: id, disposition: disposition, selectedAsCurrent: head.selected, headChanged: head.changed)
    }

    /// - Input: stable source/edition keys, never interpolated into SQL.
    /// - Output: up to two colliding immutable IDs.
    /// - What: one identity cannot silently become another guide/version or a different source.
    /// - Dependencies: binary UNIQUE identity constraints and bound SQLite parameters.
    private static func conflictingSkillEditionIDs(_ db: Connection, _ edition: ValidatedSkillImportEdition)
        throws -> [Int64] {
        let e = edition.input
        let statement = try db.prepare("""
            SELECT edition_id FROM main.versioned_skill_edition
            WHERE (guide_id=? COLLATE BINARY AND version_label=? COLLATE BINARY)
               OR (source_origin=? COLLATE BINARY AND source_locator=? COLLATE BINARY AND source_revision=? COLLATE BINARY)
            LIMIT 2
            """, [e.guideID, e.versionLabel, e.sourceOrigin, e.sourceLocator, e.sourceRevision])
        return try SQLiteSafeQuery.rows(statement).map {
            guard let id = $0[0] as? Int64, id > 0 else { throw VersionedSkillImportError.identityConflict }
            return id
        }
    }

    /// - Input: validated exact edition bindings.
    /// - Output: the matching ID only if all immutable persisted fields match byte-for-byte.
    /// - What: compare in SQLite, without allocating an untrusted stored body or accepting Swift Unicode aliases.
    /// - Dependencies: binary collation and explicit nil comparisons.
    private static func exactSkillEditionID(_ db: Connection, _ edition: ValidatedSkillImportEdition) throws -> Int64? {
        try db.scalar("""
            SELECT edition_id FROM main.versioned_skill_edition
            WHERE guide_id=? COLLATE BINARY AND version_label=? COLLATE BINARY
              AND source_origin=? COLLATE BINARY AND source_locator=? COLLATE BINARY AND source_revision=? COLLATE BINARY
              AND license_id IS ? COLLATE BINARY AND license_notice IS ? COLLATE BINARY AND author_declared IS ? COLLATE BINARY
              AND name=? COLLATE BINARY AND summary=? COLLATE BINARY AND category=? COLLATE BINARY
              AND tags=? COLLATE BINARY AND stack IS ? COLLATE BINARY AND declared_requirements IS ? COLLATE BINARY
              AND body_sha256 IS ? COLLATE BINARY LIMIT 1
            """, edition.bindings) as? Int64
    }

    /// - Input: exact new/existing guide key and current batch timestamp.
    /// - Output: whether the immutable guide was created now, retaining original creation time otherwise.
    /// - What: never updates an existing guide or touches other tables.
    /// - Dependencies: binary key and bound INSERT.
    private static func ensureSkillGuide(on db: Connection, id: String, date: Date) throws -> Bool {
        if try db.scalar("SELECT 1 FROM main.versioned_skill_guide WHERE guide_id=? COLLATE BINARY", id) != nil { return false }
        try db.run("INSERT INTO main.versioned_skill_guide(guide_id,created_at) VALUES (?,?)", id, date.timeIntervalSince1970)
        guard db.changes == 1 else { throw VersionedSkillImportError.writeFailed }
        return true
    }

    /// - Input: validated optional body bytes and expected SHA-256.
    /// - Output: exact existing body or new content-addressed row.
    /// - What: duplicates share bytes only if the stored size and BLOB match; a missing duplicate body is not silently repaired.
    /// - Dependencies: strict UTF-8/hash validation and SQLite BLOB equality.
    private static func ensureSkillBody(on db: Connection, _ edition: ValidatedSkillImportEdition,
                                        allowInsert: Bool) throws {
        guard let digest = edition.digest, let body = edition.body else { return }
        let blob = Blob(bytes: Array(body))
        if try db.scalar("SELECT 1 FROM main.versioned_skill_body WHERE body_sha256=? COLLATE BINARY", digest) != nil {
            let match = try db.scalar("""
                SELECT 1 FROM main.versioned_skill_body
                WHERE body_sha256=? COLLATE BINARY AND typeof(markdown_utf8)='blob'
                  AND byte_count=? AND markdown_utf8=? LIMIT 1
                """, digest, Int64(body.count), blob) as? Int64
            guard match == 1 else { throw VersionedSkillImportError.bodyConflict }
            return
        }
        guard allowInsert else { throw VersionedSkillImportError.bodyConflict }
        try db.run("INSERT INTO main.versioned_skill_body(body_sha256,markdown_utf8,byte_count) VALUES (?,?,?)",
                   digest, blob, Int64(body.count))
        guard db.changes == 1 else { throw VersionedSkillImportError.writeFailed }
    }

    /// - Input: exact guide/edition, import disposition and explicit head choice.
    /// - Output: whether this edition is the selected head and whether that selection changed.
    /// - What: keep never writes, ifAbsent never replaces, seed-only ifAbsentOnInsert
    ///   selects only new editions in new guides, replacement compares current selection.
    /// - Dependencies: edition ownership, head triggers and the caller's transaction.
    private static func chooseSkillHead(on db: Connection, guideID: String, editionID: Int64,
                                        choice: VersionedSkillImportHead, disposition: VersionedSkillImportReceipt.Disposition,
                                        newGuide: Bool) throws -> (selected: Bool, changed: Bool) {
        let current = try db.scalar("SELECT edition_id FROM main.versioned_skill_head WHERE guide_id=? COLLATE BINARY",
                                    guideID) as? Int64
        if let current {
            let owner = try db.scalar("""
                SELECT 1 FROM main.versioned_skill_edition WHERE edition_id=? AND guide_id=? COLLATE BINARY
                """, current, guideID) as? Int64
            guard owner == 1 else { throw VersionedSkillImportError.headConflict }
        }
        if current == editionID { return (true, false) }
        switch choice {
        case .keep:
            return (false, false)
        case .ifAbsent, .ifAbsentOnInsert:
            if case .ifAbsentOnInsert = choice, disposition != .inserted || !newGuide { return (false, false) }
            guard current == nil else { return (false, false) }
            try db.run("INSERT INTO main.versioned_skill_head(guide_id,edition_id) VALUES (?,?)", guideID, editionID)
        case .replace(let expected):
            guard current == expected else { throw VersionedSkillImportError.headConflict }
            try db.run("""
                UPDATE main.versioned_skill_head SET edition_id=? WHERE guide_id=? COLLATE BINARY AND edition_id=?
                """, editionID, guideID, expected)
        }
        guard db.changes == 1 else { throw VersionedSkillImportError.writeFailed }
        return (true, true)
    }
}
