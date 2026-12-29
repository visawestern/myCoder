import Foundation
import SQLite

/// Literal, locally revalidated reference for a future explicit draft insertion.
/// Not a prompt receipt, registry item, send request or execution permission.
package struct VersionedSkillManualDraftReference: Sendable {
    package let edition: VersionedSkillSearchHit
    package let markdown: String
    package let licenseNotice: String
    package let bodySHA256: String
    package let generation: DatabaseStartupReadReceipt
    package let catalogRevision: Int64
    fileprivate let shelf: VersionedSkillShelfSnapshot
    fileprivate let currentHead: VersionedSkillSearchHit
}

extension DatabaseManager {
    /// - Input: an explicitly disclosed edition and its real visible shelf page.
    /// - Output: one bounded literal reference, or nil on stale/hidden/invalid data.
    /// - What: read-only; checks the exact visible guide before any body re-read.
    ///   Never imports, installs, attaches to context or writes a composer draft.
    /// - Dependencies: existing immutable edition reader and v14 shelf snapshot.
    package func prepareVersionedSkillManualDraftReference(_ shown: VersionedSkillEditionBody,
        page: VersionedSkillSearchPage) throws -> VersionedSkillManualDraftReference? {
        guard page.query.shelfVisibility == .visible, let shelf = page.shelfSnapshot,
              page.generation == shown.generation, page.catalogRevision == shown.catalogRevision,
              shown.markdown.utf8.count <= 32_768,
              let head = page.hits.first(where: {
                  $0.isCurrent && $0.guideID.utf8.elementsEqual(shown.edition.guideID.utf8)
              }),
              try manualDraftShelfIsCurrent(head: head, selected: shown.edition, shelf: shelf,
                                            revision: page.catalogRevision, generation: page.generation) else { return nil }
        guard let exact = try readVersionedSkillEditionBody(guideID: shown.edition.guideID,
            editionID: shown.edition.editionID, expectedDigest: shown.bodySHA256, expectedGeneration: page.generation),
              exact.catalogRevision == page.catalogRevision,
              Self.sameDraftEdition(exact.edition, shown.edition),
              exact.markdown.utf8.elementsEqual(shown.markdown.utf8),
              exact.bodySHA256 == shown.bodySHA256,
              let notice = exact.licenseNotice, let shownNotice = shown.licenseNotice,
              notice.utf8.elementsEqual(shownNotice.utf8),
              try manualDraftShelfIsCurrent(head: head, selected: exact.edition, shelf: shelf,
                                            revision: page.catalogRevision, generation: page.generation) else { return nil }
        return .init(edition: exact.edition, markdown: exact.markdown, licenseNotice: notice,
                     bodySHA256: exact.bodySHA256, generation: exact.generation,
                     catalogRevision: exact.catalogRevision, shelf: shelf, currentHead: head)
    }

    /// - Input: the bounded receipt immediately before a future draft-only admission.
    /// - Output: true only for its same prepared visible selection and exact catalog snapshot.
    /// - What: no body read, no action or persistence; hide/restore and reset revoke old receipts.
    /// - Dependencies: v14 shelf epoch/revision, catalog revision and precise current head.
    package func isVersionedSkillManualDraftReferenceCurrent(_ reference: VersionedSkillManualDraftReference)
        throws -> Bool {
        try manualDraftShelfIsCurrent(head: reference.currentHead, selected: reference.edition, shelf: reference.shelf,
            revision: reference.catalogRevision, generation: reference.generation)
    }

    /// - Input: exact head imported from the actually displayed metadata page.
    /// - Output: a verified current visibility state in one read-only SQLite transaction.
    /// - What: checks catalog and shelf revisions before resolving this exact head, without reading text.
    /// - Dependencies: prepared connection and a fixed binary-key query.
    private func manualDraftShelfIsCurrent(head: VersionedSkillSearchHit, selected: VersionedSkillSearchHit,
        shelf: VersionedSkillShelfSnapshot, revision: Int64, generation: DatabaseStartupReadReceipt) throws -> Bool {
        guard let db, preparedReceipt(for: db) == generation else { return false }
        var admitted = false
        try db.transaction(.deferred) {
            guard try VersionedSkillShelfSchema.read(on: db) == shelf,
                  try VersionedSkillSearchSQL.revision(db) == revision else { return }
            let found = try db.scalar("""
                SELECT 1 FROM main.versioned_skill_head h
                JOIN main.versioned_skill_edition e ON h.edition_id=e.edition_id AND h.guide_id=e.guide_id COLLATE BINARY
                WHERE h.guide_id=? COLLATE BINARY AND h.edition_id=?
                  AND e.version_label=? COLLATE BINARY AND e.source_origin=? COLLATE BINARY
                  AND e.source_locator=? COLLATE BINARY AND e.source_revision=? COLLATE BINARY
                  AND e.body_sha256 IS ? COLLATE BINARY
                  AND NOT EXISTS (SELECT 1 FROM main.versioned_skill_shelf_hidden s
                                  WHERE s.guide_id=h.guide_id COLLATE BINARY) LIMIT 1
                """, head.guideID, head.editionID, head.versionLabel, head.sourceOrigin,
                     head.sourceLocator, head.sourceRevision, head.bodySHA256)
            guard found as? Int64 == 1 else { return }
            admitted = try Self.manualDraftEditionExists(selected, db: db)
        }
        return admitted && preparedReceipt(for: db) == generation
    }

    /// - Input: the exact selected historical or current edition from the disclosure receipt.
    /// - Output: one still-recorded immutable identity, never another edition.
    /// - What: verify source and digest without opening its body again.
    /// - Dependencies: exact binary predicates on the same shelf read transaction.
    private static func manualDraftEditionExists(_ item: VersionedSkillSearchHit, db: Connection) throws -> Bool {
        guard let digest = item.bodySHA256 else { return false }
        return try db.scalar("""
            SELECT 1 FROM main.versioned_skill_edition WHERE edition_id=? AND guide_id=? COLLATE BINARY
              AND version_label=? COLLATE BINARY AND source_origin=? COLLATE BINARY
              AND source_locator=? COLLATE BINARY AND source_revision=? COLLATE BINARY
              AND body_sha256=? COLLATE BINARY LIMIT 1
            """, item.editionID, item.guideID, item.versionLabel, item.sourceOrigin,
                 item.sourceLocator, item.sourceRevision, digest) as? Int64 == 1
    }

    /// - Input: the displayed edition and the freshly revalidated edition.
    /// - Output: true only for the same exact source, version, author, title and digest.
    /// - What: does not use canonical Unicode equality for source or guide identity.
    /// - Dependencies: exact UTF-8 byte comparison, immutable edition integer ID.
    private static func sameDraftEdition(_ a: VersionedSkillSearchHit, _ b: VersionedSkillSearchHit) -> Bool {
        a.editionID == b.editionID && a.isCurrent == b.isCurrent
            && a.guideID.utf8.elementsEqual(b.guideID.utf8)
            && a.versionLabel.utf8.elementsEqual(b.versionLabel.utf8)
            && a.name.utf8.elementsEqual(b.name.utf8)
            && a.sourceOrigin.utf8.elementsEqual(b.sourceOrigin.utf8)
            && a.sourceLocator.utf8.elementsEqual(b.sourceLocator.utf8)
            && a.sourceRevision.utf8.elementsEqual(b.sourceRevision.utf8)
            && sameDraftOptionalBytes(a.authorDeclared, b.authorDeclared)
            && sameDraftOptionalBytes(a.licenseID, b.licenseID)
            && sameDraftOptionalBytes(a.bodySHA256, b.bodySHA256)
    }

    /// - Input: two optional metadata literals.
    /// - Output: exact equality including explicit absence.
    /// - What: no canonicalization or inferred license/author.
    /// - Dependencies: UTF-8 byte identity.
    private static func sameDraftOptionalBytes(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (a?, b?): return a.utf8.elementsEqual(b.utf8)
        default: return false
        }
    }
}
