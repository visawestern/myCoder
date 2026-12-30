import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: explicit bounded local search, current generation and optional opaque cursor.
    /// - Output: one current-head metadata page, or nil on stale/unavailable evidence.
    /// - What: use FTS5 BM25 for literal words and exact filters before LIMIT.
    ///   Never select guide markdown, credentials, chat history or execute a skill.
    /// - Dependencies: current head index, read catalog revision and stable cursor.
    package func searchVersionedSkills(_ query: VersionedSkillSearchQuery,
                                       cursor: VersionedSkillSearchCursor? = nil,
                                       expectedGeneration: DatabaseStartupReadReceipt) throws -> VersionedSkillSearchPage? {
        guard let db, preparedReceipt(for: db) == expectedGeneration else { return nil }
        var result: VersionedSkillSearchPage?
        try db.transaction(.deferred) {
            let shelf = query.shelfVisibility == .all ? nil : try VersionedSkillShelfSchema.read(on: db)
            guard query.shelfVisibility == .all || shelf != nil,
                  let revision = try VersionedSkillSearchSQL.revision(db),
                  cursor.map({ $0.query == query && $0.generation == expectedGeneration
                      && $0.revision == revision && $0.shelfSnapshot == shelf }) ?? true,
                  let rows = try Self.versionedSkillSearchRows(db, query: query, cursor: cursor)
            else { return }
            let hasMore = rows.count > query.limit
            let hits = Array(rows.prefix(query.limit))
            let next = hasMore ? Self.versionedSkillNextCursor(query: query, hits: hits, revision: revision,
                generation: expectedGeneration, previous: cursor, shelf: shelf) : nil
            result = .init(query: query, generation: expectedGeneration, catalogRevision: revision,
                           hits: hits, hasMore: hasMore, nextCursor: next, shelfSnapshot: shelf)
        }
        return preparedReceipt(for: db) == expectedGeneration ? result : nil
    }

    /// - Input: one actual visible metadata page from the local catalogue.
    /// - Output: true only for its unchanged shelf epoch, current revision and still visible results.
    /// - What: denial-only observation for an already selected local reference; no body or note read.
    /// - Dependencies: same prepared SQLite connection and exact shelf/catalog snapshot.
    package func isVersionedSkillVisibleSearchPageCurrent(_ page: VersionedSkillSearchPage) throws -> Bool {
        guard page.query.shelfVisibility == .visible, let shelf = page.shelfSnapshot,
              let db, preparedReceipt(for: db) == page.generation else { return false }
        var observed: PassiveVisualHistoryReadStamp?
        try db.transaction(.deferred) {
            guard try VersionedSkillShelfSchema.read(on: db) == shelf,
                  try VersionedSkillSearchSQL.revision(db) == page.catalogRevision,
                  let stamp = try PassiveVisualHistorySQL.readStamp(db) else { return }
            for hit in page.hits {
                guard hit.isCurrent, try Self.hasExactShelfHead(hit, db: db),
                      try db.scalar("""
                    SELECT 1 FROM main.versioned_skill_shelf_hidden
                    WHERE guide_id=? COLLATE BINARY LIMIT 1
                    """, hit.guideID) == nil else { return }
            }
            observed = stamp
        }
        guard let observed, preparedReceipt(for: db) == page.generation,
              try PassiveVisualHistorySQL.readStamp(db) == observed,
              preparedReceipt(for: db) == page.generation else { return false }
        return true
    }

    /// Ranked browsing may be refined after a bounded offset. Empty-text
    /// manual browsing instead uses exact edition ID keyset pagination.
    private static let versionedSkillRankedOffsetLimit: Int64 = 4_096

    /// - Input: normalized query and already validated cursor.
    /// - Output: at most limit+1 compact rows, nil if any row is damaged.
    /// - What: exact current-head join deduplicates guide editions before rank;
    ///   reference-only entries are opt-in. All query values are bound.
    /// - Dependencies: fixed FTS and metadata projections.
    private static func versionedSkillSearchRows(_ db: Connection, query: VersionedSkillSearchQuery,
                                                 cursor: VersionedSkillSearchCursor?) throws -> [VersionedSkillSearchHit]? {
        guard let search = versionedSkillSearchStatement(query: query, cursor: cursor) else { return nil }
        let raw = try SQLiteSafeQuery.rows(db.prepare(search.sql, search.bindings))
        let ranked = query.matchExpression != nil
        let hits = raw.compactMap(VersionedSkillSearchSQL.decode)
        guard hits.count == raw.count, hits.allSatisfy({ $0.isCurrent && (ranked == ($0.rank != nil)) }),
              Set(hits.map { Data($0.guideID.utf8) }).count == hits.count else { return nil }
        return hits
    }

    /// - Input: bounded normalized search and already validated optional cursor.
    /// - Output: static SQL plus separate bound values.
    /// - What: expose the exact production plan internally for query-plan tests.
    /// - Dependencies: fixed FTS/metadata predicates and byte-exact labels.
    static func versionedSkillSearchStatement(query: VersionedSkillSearchQuery,
        cursor: VersionedSkillSearchCursor?) -> (sql: String, bindings: [Binding?])? {
        let ranked = query.matchExpression != nil
        var conditions = VersionedSkillSearchSQL.metadataConditions
        var bindings: [Binding?] = []
        if let match = query.matchExpression {
            guard cursor?.beforeEditionID == nil,
                  (0...versionedSkillRankedOffsetLimit).contains(cursor?.rankedOffset ?? 0) else { return nil }
            conditions.insert("versioned_skill_search MATCH ?", at: 0)
            bindings.append(match)
        } else {
            guard (cursor?.rankedOffset ?? 0) == 0 else { return nil }
            if let before = cursor?.beforeEditionID {
                guard before > 0 else { return nil }
                conditions.append("h.edition_id<?")
                bindings.append(before)
            }
        }
        if query.shelfVisibility != .all {
            let hidden = """
                EXISTS (SELECT 1 FROM main.versioned_skill_shelf_hidden s
                        WHERE s.guide_id=e.guide_id COLLATE BINARY)
                """
            conditions.append(query.shelfVisibility == .hidden ? hidden : "NOT " + hidden)
        }
        if !query.includeReferenceOnly { conditions.append("e.body_sha256 IS NOT NULL") }
        if let category = query.category {
            conditions.append("e.category COLLATE BINARY=?")
            bindings.append(category)
        }
        if let version = query.versionLabel {
            conditions.append("e.version_label COLLATE BINARY=?")
            bindings.append(version)
        }
        if let tag = query.tag {
            conditions.append(VersionedSkillSearchSQL.exactTagPredicate(isStack: false))
            bindings.append(tag)
        }
        if let stack = query.stack {
            conditions.append(VersionedSkillSearchSQL.exactTagPredicate(isStack: true))
            bindings.append(stack)
        }
        if query.evidence != .any {
            // Same last recorded observation as the edition detail, scoped to its exact bytes.
            let last = """
                (SELECT v.outcome FROM versioned_skill_verification v
                 WHERE v.edition_id=e.edition_id AND v.body_sha256=e.body_sha256
                 ORDER BY v.verification_id DESC LIMIT 1)
                """
            if query.evidence == .missing {
                conditions.append(last + " IS NULL")
            } else {
                conditions.append(last + " = ?")
                bindings.append(query.evidence.rawValue)
            }
        }
        bindings.append(Int64(query.limit + 1))
        if ranked { bindings.append(cursor?.rankedOffset ?? 0) }
        let from = ranked
            ? "versioned_skill_search JOIN versioned_skill_edition e ON e.edition_id=versioned_skill_search.rowid"
                + " " + VersionedSkillSearchSQL.headJoin
            : "versioned_skill_head h JOIN versioned_skill_edition e ON e.edition_id=h.edition_id"
                + " AND e.guide_id COLLATE BINARY=h.guide_id COLLATE BINARY"
        let order = ranked ? "lexical_rank ASC, e.guide_id COLLATE BINARY ASC, e.edition_id ASC" : "h.edition_id DESC"
        let sql = """
            SELECT \(VersionedSkillSearchSQL.projection(ranked: ranked)) FROM \(from)
            \(VersionedSkillSearchSQL.bodyMetadataJoin)
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY \(order) LIMIT ? \(ranked ? "OFFSET ?" : "")
            """
        return (sql, bindings)
    }

    /// - Input: exactly the returned bounded page and immutable cursor context.
    /// - Output: new opaque cursor, nil at the ranked offset safety bound.
    /// - What: no unbounded from-start search or guessed catalog revision.
    /// - Dependencies: safe page limits and edition keyset ordering.
    private static func versionedSkillNextCursor(query: VersionedSkillSearchQuery,
        hits: [VersionedSkillSearchHit], revision: Int64, generation: DatabaseStartupReadReceipt,
        previous: VersionedSkillSearchCursor?, shelf: VersionedSkillShelfSnapshot?) -> VersionedSkillSearchCursor? {
        guard let last = hits.last else { return nil }
        if query.matchExpression != nil {
            let offset = previous?.rankedOffset ?? 0
            guard offset >= 0, offset <= versionedSkillRankedOffsetLimit - Int64(hits.count) else { return nil }
            return .init(query: query, generation: generation, revision: revision, beforeEditionID: nil,
                         rankedOffset: offset + Int64(hits.count), shelfSnapshot: shelf)
        }
        return .init(query: query, generation: generation, revision: revision, beforeEditionID: last.editionID,
                     rankedOffset: 0, shelfSnapshot: shelf)
    }

    /// - Input: exact guide ID and current catalog generation, optional exact history cursor.
    /// - Output: at most 32 edition metadata rows in descending immutable ID order.
    /// - What: no full catalog scan, guide bodies or current-setting inference.
    /// - Dependencies: binary edition owner and catalog revision.
    package func listVersionedSkillEditions(guideID: String, cursor: VersionedSkillEditionCursor? = nil,
        limit: Int = 20, expectedGeneration: DatabaseStartupReadReceipt) throws -> VersionedSkillEditionPage? {
        guard VersionedSkillCatalogIdentity.validIdentifier(guideID, maxBytes: VersionedSkillCatalogLimits.identityBytes),
              let db, preparedReceipt(for: db) == expectedGeneration else { return nil }
        let limit = min(max(1, limit), VersionedSkillCatalogLimits.maxHistoryResults)
        var result: VersionedSkillEditionPage?
        try db.transaction(.deferred) {
            guard let revision = try VersionedSkillSearchSQL.revision(db),
                  cursor.map({ $0.guideID.utf8.elementsEqual(guideID.utf8) && $0.generation == expectedGeneration
                      && $0.revision == revision && $0.limit == limit && $0.beforeEditionID > 0 }) ?? true,
                  let rows = try Self.versionedSkillHistoryRows(db, guideID: guideID, before: cursor?.beforeEditionID,
                                                              limit: limit + 1) else { return }
            let editions = Array(rows.prefix(limit))
            let hasMore = rows.count > limit
            let next = hasMore ? editions.last.map { VersionedSkillEditionCursor(guideID: guideID,
                generation: expectedGeneration, revision: revision, beforeEditionID: $0.editionID, limit: limit) } : nil
            result = .init(guideID: guideID, generation: expectedGeneration, catalogRevision: revision, editions: editions,
                           hasMore: hasMore, nextCursor: next)
        }
        return preparedReceipt(for: db) == expectedGeneration ? result : nil
    }

    /// - Input: exact selected guide and literal declared version label.
    /// - Output: one exact historical or current metadata receipt, not a body.
    /// - What: use the unique guide/version key; never substitute the current
    ///   head or scan all versions to find the requested label.
    /// - Dependencies: binary identity, unique edition index and read revision.
    package func readVersionedSkillEdition(guideID: String, versionLabel: String,
        expectedGeneration: DatabaseStartupReadReceipt) throws -> VersionedSkillEditionMetadataReceipt? {
        typealias Identity = VersionedSkillCatalogIdentity
        typealias Limits = VersionedSkillCatalogLimits
        guard Identity.validIdentifier(guideID, maxBytes: Limits.identityBytes),
              Identity.validIdentifier(versionLabel, maxBytes: Limits.identityBytes),
              let db, preparedReceipt(for: db) == expectedGeneration else { return nil }
        var result: VersionedSkillEditionMetadataReceipt?
        try db.transaction(.deferred) {
            guard let revision = try VersionedSkillSearchSQL.revision(db),
                  let rows = try Self.versionedSkillHistoryRows(db, guideID: guideID, before: nil,
                                                              limit: 2, versionLabel: versionLabel),
                  rows.count == 1, let hit = rows.first, hit.versionLabel.utf8.elementsEqual(versionLabel.utf8)
            else { return }
            result = .init(edition: hit, generation: expectedGeneration, catalogRevision: revision)
        }
        return preparedReceipt(for: db) == expectedGeneration ? result : nil
    }

    /// - Input: exact guide, optional previous immutable edition ID and bounded count.
    /// - Output: metadata only from that guide, with current edition marker if known.
    /// - What: bind all values and refuse malformed rows, without opening bodies.
    /// - Dependencies: edition owner index and shared metadata projection.
    private static func versionedSkillHistoryRows(_ db: Connection, guideID: String,
                                                  before: Int64?, limit: Int, versionLabel: String? = nil) throws -> [VersionedSkillSearchHit]? {
        var conditions = VersionedSkillSearchSQL.metadataConditions
        conditions.append("e.guide_id COLLATE BINARY=?")
        var args: [Binding?] = [guideID]
        if let versionLabel {
            conditions.append("e.version_label COLLATE BINARY=?")
            args.append(versionLabel)
        }
        if let before {
            conditions.append("e.edition_id<?")
            args.append(before)
        }
        args.append(Int64(limit))
        let raw = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT \(VersionedSkillSearchSQL.projection(ranked: false)) FROM versioned_skill_edition e
            \(VersionedSkillSearchSQL.historyHeadJoin) \(VersionedSkillSearchSQL.bodyMetadataJoin)
            WHERE \(conditions.joined(separator: " AND ")) ORDER BY e.edition_id DESC LIMIT ?
            """, args))
        let rows = raw.compactMap(VersionedSkillSearchSQL.decode)
        guard rows.count == raw.count, rows.allSatisfy({ $0.guideID.utf8.elementsEqual(guideID.utf8) }) else { return nil }
        return rows
    }
}
