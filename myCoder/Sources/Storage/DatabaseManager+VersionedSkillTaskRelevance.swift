import Foundation
import SQLite

extension DatabaseManager {
    /// - Input: bounded local lexical query, exact prepared generation and optional captured shelf.
    /// - Output: current-head metadata shortlist (including empty result), or nil
    ///   for unavailable/stale/damaged catalog evidence.
    /// - What: passive ranked OR, verified per-topic match evidence and exact
    ///   declared filters and visible shelf before top-K; no body, history, model or tool lookup.
    /// - Dependencies: FTS5, catalog/shelf revisions and existing metadata projection.
    package func searchVersionedSkillsForTask(_ query: VersionedSkillTaskRelevanceQuery,
        expectedGeneration: DatabaseStartupReadReceipt,
        expectedShelf: VersionedSkillShelfSnapshot? = nil) throws -> VersionedSkillTaskRelevancePage? {
        guard let db, preparedReceipt(for: db) == expectedGeneration else { return nil }
        var result: VersionedSkillTaskRelevancePage?
        try db.transaction(.deferred) {
            guard let revision = try VersionedSkillSearchSQL.revision(db),
                  let shelf = try VersionedSkillShelfSchema.read(on: db),
                  expectedShelf.map({ $0 == shelf }) ?? true else { return }
            let matches: [VersionedSkillTaskRelevanceMatch]
            if let statement = Self.versionedSkillTaskRelevanceStatement(query: query) {
                let raw = try SQLiteSafeQuery.rows(db.prepare(statement.sql, statement.bindings))
                matches = raw.compactMap { Self.decodeTaskRelevance($0, query: query) }
                guard matches.count == raw.count,
                      Set(matches.map { Data($0.edition.guideID.utf8) }).count == matches.count else { return }
            } else {
                // Generic words or explicit stack alone cannot become a browse.
                matches = []
            }
            result = .init(query: query, generation: expectedGeneration, catalogRevision: revision,
                shelfSnapshot: shelf, matches: Array(matches.prefix(query.limit)), hasMore: matches.count > query.limit)
        }
        return preparedReceipt(for: db) == expectedGeneration ? result : nil
    }

    /// - Input: a previously returned task metadata page for this prepared database.
    /// - Output: true only for its current exact catalog/shelf snapshot and visible returned IDs.
    /// - What: hide/restore, revision change or database reset revokes an old receipt; no body read or authority.
    /// - Dependencies: prepared generation, one read transaction and binary shelf identities.
    package func isVersionedSkillTaskRelevanceCurrent(_ page: VersionedSkillTaskRelevancePage) throws -> Bool {
        guard let db, preparedReceipt(for: db) == page.generation else { return false }
        var observed: PassiveVisualHistoryReadStamp?
        try db.transaction(.deferred) {
            guard try VersionedSkillSearchSQL.revision(db) == page.catalogRevision,
                  try VersionedSkillShelfSchema.read(on: db) == page.shelfSnapshot,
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

    /// - Input: fixed projection plus exact SQLite FTS topic bitset/count.
    /// - Output: metadata and corresponding verified normalized topic matches.
    /// - What: reject malformed evidence; no approximate re-tokenization or
    ///   assumption that the query is actually applicable.
    /// - Dependencies: shared metadata decoder and bounded topic positions.
    private static func decodeTaskRelevance(_ row: [Binding?], query: VersionedSkillTaskRelevanceQuery)
        -> VersionedSkillTaskRelevanceMatch? {
        guard row.count == 20, !query.terms.isEmpty,
              query.terms.count <= VersionedSkillCatalogLimits.maxSearchTerms,
              let hit = VersionedSkillSearchSQL.decode(Array(row.prefix(18))),
              hit.isCurrent, hit.rank != nil, hit.bodySHA256 != nil,
              let mask = row[18] as? Int64, mask > 0, mask < (Int64(1) << query.terms.count),
              let count = row[19] as? Int64, count == Int64(mask.nonzeroBitCount) else { return nil }
        let matched = query.terms.enumerated().compactMap { index, term in
            mask & (Int64(1) << index) != 0 ? term : nil
        }
        guard Int64(matched.count) == count else { return nil }
        return .init(edition: hit, matchedTopics: matched)
    }

    /// - Input: one bounded validated lexical task query.
    /// - Output: fixed rank/evidence statement with separately bound values.
    /// - What: exact FTS evidence per topic, multi-topic tier before weaker
    ///   one-topic hits, then BM25/deterministic tie order. Single-topic queries
    ///   remain useful; no broad browse or selected body load.
    /// - Dependencies: existing FTS5 index and fixed metadata SQL predicates.
    static func versionedSkillTaskRelevanceStatement(query: VersionedSkillTaskRelevanceQuery)
        -> (sql: String, bindings: [Binding?])? {
        guard let match = query.matchExpression,
              (1...VersionedSkillCatalogLimits.maxSearchTerms).contains(query.terms.count) else { return nil }
        // The SQL structure grows by only the bounded number of topics; all
        // individual expressions and bit positions are bound parameters.
        let expressions = query.individualMatchExpressions
        let topicRows = expressions.map { _ in
            "SELECT rowid, ? AS topic_bit FROM versioned_skill_search WHERE versioned_skill_search MATCH ?"
        }.joined(separator: " UNION ALL ")
        var args: [Binding?] = []
        for (index, expression) in expressions.enumerated() {
            args.append(Int64(1) << index)
            args.append(expression)
        }
        var conditions = ["versioned_skill_search MATCH ?"] + VersionedSkillSearchSQL.metadataConditions
        conditions.append("e.body_sha256 IS NOT NULL")
        conditions.append("""
            NOT EXISTS (SELECT 1 FROM main.versioned_skill_shelf_hidden s
                        WHERE s.guide_id=e.guide_id COLLATE BINARY)
            """)
        args.append(match)
        if let tag = query.tag {
            conditions.append(VersionedSkillSearchSQL.exactTagPredicate(isStack: false))
            args.append(tag)
        }
        if let stack = query.stack {
            conditions.append(VersionedSkillSearchSQL.exactTagPredicate(isStack: true))
            args.append(stack)
        }
        args.append(Int64(query.limit + 1))
        let sql = """
            WITH topic_matches(rowid, topic_bit) AS (\(topicRows)),
            evidence AS (
                SELECT rowid, SUM(topic_bit) AS topic_mask, COUNT(*) AS topic_count
                FROM topic_matches GROUP BY rowid
            )
            SELECT \(VersionedSkillSearchSQL.projection(ranked: true)), evidence.topic_mask, evidence.topic_count
            FROM versioned_skill_search
            JOIN evidence ON evidence.rowid=versioned_skill_search.rowid
            JOIN versioned_skill_edition e ON e.edition_id=versioned_skill_search.rowid
            \(VersionedSkillSearchSQL.headJoin)
            \(VersionedSkillSearchSQL.bodyMetadataJoin)
            WHERE \(conditions.joined(separator: " AND "))
            ORDER BY CASE WHEN evidence.topic_count>=2 THEN 0 ELSE 1 END,
                lexical_rank ASC, e.guide_id COLLATE BINARY ASC, e.edition_id ASC
            LIMIT ?
            """
        return (sql, args)
    }
}
