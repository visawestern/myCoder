import Foundation

/// Literal metadata search only: no executable guide bodies, tool permissions
/// or request text are retained by this value.
package struct VersionedSkillSearchQuery: Equatable, Sendable {
    package enum Evidence: String, CaseIterable, Sendable {
        case any, passed, failed, inconclusive, missing
    }

    package enum ShelfVisibility: Hashable, Sendable { case all, visible, hidden }

    package let evidence: Evidence
    package let shelfVisibility: ShelfVisibility
    package let matchLastPrefix: Bool
    package let terms: [String]
    package let category: String?
    package let tag: String?
    package let stack: String?
    package let versionLabel: String?
    package let includeReferenceOnly: Bool
    package let limit: Int

    /// - Input: explicit local search terms and optional declared metadata filters.
    /// - Output: normalized bounded terms, or nil for unsafe/oversized input.
    /// - What: treat FTS operators as literal words, never executable syntax.
    /// - Dependencies: bounded Unicode tokenization and exact filter labels.
    package init?(text: String, category: String? = nil, tag: String? = nil, stack: String? = nil,
                  versionLabel: String? = nil, evidence: Evidence = .any, matchLastPrefix: Bool = false,
                  includeReferenceOnly: Bool = false, shelfVisibility: ShelfVisibility = .all, limit: Int = 8) {
        guard let terms = Self.literalTerms(text),
              Self.validFilter(category, maxBytes: VersionedSkillCatalogLimits.identityBytes),
              Self.validFilter(tag, maxBytes: 256), Self.validFilter(stack, maxBytes: 256),
              Self.validFilter(versionLabel, maxBytes: VersionedSkillCatalogLimits.identityBytes) else { return nil }
        self.evidence = evidence
        self.shelfVisibility = shelfVisibility
        self.matchLastPrefix = matchLastPrefix && (terms.last?.count ?? 0) >= 3
        self.terms = terms
        self.category = category
        self.tag = tag
        self.stack = stack
        self.versionLabel = versionLabel
        self.includeReferenceOnly = includeReferenceOnly
        self.limit = min(max(1, limit), VersionedSkillCatalogLimits.maxSearchResults)
    }

    /// - Input: one explicit user search string, not an entire conversation.
    /// - Output: at most eight distinct literal Unicode words.
    /// - What: reject ambiguous punctuation-only queries, controls and overlong
    ///   input rather than silently widening the search or interpreting operators.
    /// - Dependencies: NFC, Unicode character categories and bounded terms.
    private static func literalTerms(_ input: String) -> [String]? {
        let maxBytes = VersionedSkillCatalogLimits.maxSearchTerms * VersionedSkillCatalogLimits.maxSearchTermBytes
        guard input.utf8.count <= maxBytes,
              !input.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
              }) else { return nil }
        let value = input.precomposedStringWithCanonicalMapping.lowercased()
        guard value.utf8.count <= maxBytes else { return nil }
        let wordCharacters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        var words: [String] = []
        var seen = Set<String>()
        var word = ""
        for scalar in value.unicodeScalars {
            if wordCharacters.contains(scalar) {
                word.unicodeScalars.append(scalar)
                guard word.utf8.count <= VersionedSkillCatalogLimits.maxSearchTermBytes else { return nil }
            } else {
                guard append(&word, to: &words, seen: &seen) else { return nil }
            }
        }
        guard append(&word, to: &words, seen: &seen) else { return nil }
        if words.isEmpty && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        return words
    }

    /// - Input: the current literal token and bounded output.
    /// - Output: false when adding it would exceed the limit.
    /// - What: remove repeated tokens without weighting them twice.
    /// - Dependencies: exact normalized token values.
    private static func append(_ word: inout String, to words: inout [String],
                               seen: inout Set<String>) -> Bool {
        defer { word = "" }
        guard !word.isEmpty else { return true }
        guard word.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return false }
        if seen.insert(word).inserted {
            guard words.count < VersionedSkillCatalogLimits.maxSearchTerms else { return false }
            words.append(word)
        }
        return true
    }

    /// - Input: an optional literal filter label and its byte limit.
    /// - Output: true for no filter or a valid bounded exact label.
    /// - What: do not normalize, pad or infer a declared identity.
    /// - Dependencies: VersionedSkillCatalogIdentity.
    private static func validFilter(_ value: String?, maxBytes: Int) -> Bool {
        guard let value else { return true }
        return VersionedSkillCatalogIdentity.validIdentifier(value, maxBytes: maxBytes)
    }

    /// FTS syntax is constructed solely from the bounded literal terms above.
    var matchExpression: String? {
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"" + $0 + "\"" }.joined(separator: " AND ") + (matchLastPrefix ? "*" : "")
    }

    /// Exact byte identity matters for declared labels and cursor association.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.matchLastPrefix == rhs.matchLastPrefix && lhs.evidence == rhs.evidence
            && lhs.terms == rhs.terms && same(lhs.category, rhs.category) && same(lhs.tag, rhs.tag)
            && same(lhs.stack, rhs.stack) && same(lhs.versionLabel, rhs.versionLabel)
            && lhs.includeReferenceOnly == rhs.includeReferenceOnly && lhs.limit == rhs.limit
            && lhs.shelfVisibility == rhs.shelfVisibility
    }

    /// - Input: two optional declared filter labels.
    /// - Output: true for two nils or byte-identical text.
    /// - What: reject canonically equal but byte-distinct cursor labels.
    /// - Dependencies: UTF-8 element equality.
    private static func same(_ lhs: String?, _ rhs: String?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (left?, right?): return left.utf8.elementsEqual(right.utf8)
        default: return false
        }
    }
}

/// Compact stored metadata. Rank is a local lexical relevance signal,
/// never a claim of compatibility, verification, authority or execution.
package struct VersionedSkillSearchHit: Identifiable, Equatable, Sendable {
    package let editionID: Int64
    package let guideID: String
    package let versionLabel: String
    package let sourceOrigin: String
    package let sourceLocator: String
    package let sourceRevision: String
    package let licenseID: String?
    package let authorDeclared: String?
    package let name: String
    package let summary: String
    package let category: String
    package let tags: [String]
    package let stack: [String]?
    package let declaredRequirements: [String]?
    package let bodySHA256: String?
    package let importedAt: Date
    package let isCurrent: Bool
    package let rank: Double?
    package var id: Int64 { editionID }
}

/// Opaque cursor associated with exactly one query and catalog revision.
package struct VersionedSkillSearchCursor: Equatable, Sendable {
    let query: VersionedSkillSearchQuery
    let generation: DatabaseStartupReadReceipt
    let revision: Int64
    let beforeEditionID: Int64?
    let rankedOffset: Int64
    let shelfSnapshot: VersionedSkillShelfSnapshot?
}

package struct VersionedSkillSearchPage: Equatable, Sendable {
    package let query: VersionedSkillSearchQuery
    package let generation: DatabaseStartupReadReceipt
    package let catalogRevision: Int64
    package let hits: [VersionedSkillSearchHit]
    package let hasMore: Bool
    package let nextCursor: VersionedSkillSearchCursor?
    let shelfSnapshot: VersionedSkillShelfSnapshot?

    /// - Input: an earlier page from a user-requested browse visit.
    /// - Output: true only when both belong to the same shelf snapshot.
    /// - What: prevents jumping to a new first page through a stale previous control.
    /// - Dependencies: immutable preference epoch and revision.
    package func hasMatchingShelfSnapshot(_ previous: Self?) -> Bool {
        previous.map { $0.shelfSnapshot == shelfSnapshot } ?? false
    }
}

/// Exact guide history cursor, not a mutable name or category query.
package struct VersionedSkillEditionCursor: Equatable, Sendable {
    let guideID: String
    let generation: DatabaseStartupReadReceipt
    let revision: Int64
    let beforeEditionID: Int64
    let limit: Int
}

package struct VersionedSkillEditionPage: Equatable, Sendable {
    package let guideID: String
    package let generation: DatabaseStartupReadReceipt
    package let catalogRevision: Int64
    package let editions: [VersionedSkillSearchHit]
    package let hasMore: Bool
    package let nextCursor: VersionedSkillEditionCursor?
    package var nextBeforeEditionID: Int64? { nextCursor?.beforeEditionID }
}

/// One exact edition metadata lookup in a current catalog read snapshot.
package struct VersionedSkillEditionMetadataReceipt: Equatable, Sendable {
    package let edition: VersionedSkillSearchHit
    package let generation: DatabaseStartupReadReceipt
    package let catalogRevision: Int64
}

/// An independently recorded verification fact, not an action or authority.
package struct VersionedSkillVerification: Identifiable, Equatable, Sendable {
    package let verificationID: Int64
    package let checkKind: String
    package let environment: String
    /// Literal observed status, not compatibility with the current task.
    package let outcome: String
    package let observedAt: Date
    package let detail: String
    package var id: Int64 { verificationID }
}

/// Explicitly selected saved edition, with its locally validated body bytes
/// represented as inert text. Selection never installs or invokes a skill.
package struct VersionedSkillEditionBody: Equatable, Sendable {
    package let edition: VersionedSkillSearchHit
    package let markdown: String
    package let bodySHA256: String
    package let licenseNotice: String?
    package let verifications: [VersionedSkillVerification]
    package let hasMoreVerifications: Bool
    package let hasInvalidVerificationRecords: Bool
    package let generation: DatabaseStartupReadReceipt
    package let catalogRevision: Int64
}
