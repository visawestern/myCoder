import Foundation
import MyCoderCore
import MyCoderStorage

/// Read-only, locally scoped catalogue suggestions. This module deliberately
/// has no prompt renderer, body reader, installation path or execution grant.
/// Its capture is not a replacement for G-A1's actual host route/admission.
package enum TaskGuidanceMetadataShortlist {
    package static let maximumSuggestions = 5

    /// A receipt already computed and independently bound to a current human
    /// request by the caller. The database identity is an observation only.
    package struct Capture: Equatable, Sendable {
        fileprivate let guidance: TaskGuidanceCardPlan.Receipt
        fileprivate let generation: DatabaseStartupReadReceipt
        fileprivate let catalogRevision: Int64
        fileprivate let databaseIdentity: ObjectIdentifier
        fileprivate let query: VersionedSkillTaskRelevanceQuery

        /// - Input: the supplied task-guidance receipt and current catalogue identity.
        /// - Output: bounded literal metadata query capture, or nil for conversation/unknown stack.
        /// - What: derive a shortlist only from the fixed host profile vocabulary; no raw prompt or lookup.
        /// - Dependencies: TaskGuidanceCardPlan and VersionedSkillTaskRelevanceQuery.
        package init?(guidance: TaskGuidanceCardPlan.Receipt,
                      generation: DatabaseStartupReadReceipt, catalogRevision: Int64,
                      databaseIdentity: ObjectIdentifier) {
            let recommendation = guidance.recommendation
            guard catalogRevision >= 0, let hint = recommendation.catalogHint else { return nil }
            switch recommendation.recommendedProfile {
            case .conversation, .brainstorm: return nil
            case .research, .deepResearch: break
            case .projectArchitecture, .atomicTaskPlanning, .implementation, .repair, .testing, .codeReview:
                guard hint.verifiedStack != nil else { return nil }
            }
            guard let query = VersionedSkillTaskRelevanceQuery(
                taskText: hint.queryText, stack: hint.verifiedStack,
                limit: TaskGuidanceMetadataShortlist.maximumSuggestions),
                !query.terms.isEmpty else { return nil }
            self.guidance = guidance
            self.generation = generation
            self.catalogRevision = catalogRevision
            self.databaseIdentity = databaseIdentity
            self.query = query
        }
    }

    /// Immutable local metadata only. The title is deliberately descriptive
    /// data, never a trusted instruction, prompt fragment or selected skill.
    package struct Suggestion: Equatable, Sendable {
        package let edition: PointSkillRecommendationProjection.Edition
        package let title: String?
        package let matchedTopics: [VersionedSkillTaskRelevanceQuery.Term]
        package let exactDeclaredStack: String?
    }

    /// Opaque until the caller's last local publication check. Raw indexed
    /// summaries and search scores remain private; there is no body field.
    package struct Prepared: Sendable {
        fileprivate let capture: Capture
        fileprivate let page: VersionedSkillTaskRelevancePage
        fileprivate let suggestions: [Suggestion]
    }

    /// - Input: captured task identity, actual prepared database, current host observation.
    /// - Output: an opaque shortlist or nil for a changed or unavailable owner/catalogue.
    /// - What: one bounded metadata lookup; no filesystem scan, model, prompt or tool.
    /// - Dependencies: existing read-only search and exact shelf/current checks.
    @MainActor
    package static func prepare(_ capture: Capture, database: DatabaseManager,
                                current: () -> Capture?) throws -> Prepared? {
        guard current() == capture, matches(capture, database: database),
              let page = try database.searchVersionedSkillsForTask(capture.query,
                  expectedGeneration: capture.generation),
              page.query == capture.query, page.generation == capture.generation,
              page.catalogRevision == capture.catalogRevision,
              try database.isVersionedSkillTaskRelevanceCurrent(page),
              current() == capture, matches(capture, database: database),
              try database.isVersionedSkillTaskRelevanceCurrent(page) else { return nil }
        // A host observation may synchronously change SQLite shelf/revision.
        // The final read is after that callback; no host callback follows it.
        var suggestions: [Suggestion] = []
        for match in page.matches {
            guard suggestions.count < maximumSuggestions else { break }
            let hit = match.edition
            guard hit.isCurrent, match.hasMultipleTopics, let license = hit.licenseID, !license.isEmpty,
                  let edition = PointSkillRecommendationProjection.Edition(hit: hit),
                  capture.query.stack.map({ stack in hit.stack?.contains(where: {
                      $0.utf8.elementsEqual(stack.utf8)
                  }) == true }) ?? true else { continue }
            // Reasons are fixed query terms actually matched by SQLite. A
            // fabricated or unrelated term may not become an observed reason.
            let matched = capture.query.terms.filter { match.matchedTopics.contains($0) }
            guard matched == match.matchedTopics, matched.count >= 2 else { continue }
            suggestions.append(.init(edition: edition, title: safeTitle(hit.name),
                                     matchedTopics: matched, exactDeclaredStack: capture.query.stack))
        }
        return .init(capture: capture, page: page, suggestions: suggestions)
    }

    /// - Input: already prepared metadata, the same live database and freshly observed task identity.
    /// - Output: the bounded local display suggestions, or nil on stale ownership/shelf/catalogue.
    /// - What: revocation at the last local publication boundary; no dispatch or skill authority.
    /// - Dependencies: exact capture comparison and isVersionedSkillTaskRelevanceCurrent.
    @MainActor
    package static func metadataForPublication(_ prepared: Prepared, database: DatabaseManager,
                                               current: () -> Capture?) throws -> [Suggestion]? {
        guard current() == prepared.capture, matches(prepared.capture, database: database),
              try database.isVersionedSkillTaskRelevanceCurrent(prepared.page),
              current() == prepared.capture, matches(prepared.capture, database: database),
              try database.isVersionedSkillTaskRelevanceCurrent(prepared.page) else { return nil }
        // The immediately preceding storage check follows the final host
        // callback, so a same-owner reentrant hide/restore cannot revive data.
        return prepared.suggestions
    }

    /// - Input: captured database identity and actual database.
    /// - Output: true only for the same object and prepared generation.
    /// - What: a different bridge/database cannot borrow a metadata page.
    /// - Dependencies: ObjectIdentifier and existing startupReadReceipt.
    private static func matches(_ capture: Capture, database: DatabaseManager) -> Bool {
        ObjectIdentifier(database) == capture.databaseIdentity
            && database.startupReadReceipt == capture.generation
    }

    /// - Input: a descriptive metadata title.
    /// - Output: exact bounded safe display value or nil.
    /// - What: exclude changed/redacted or multiline text; no command or prompt parsing.
    /// - Dependencies: SecretRedactor and UTF-8 identity.
    private static func safeTitle(_ title: String) -> String? {
        guard !title.isEmpty, title.utf8.count <= 240,
              title.utf8.elementsEqual(title.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
              !title.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.illegalCharacters.contains($0)
              }),
              title.utf8.elementsEqual(SecretRedactor.redact(title).utf8) else { return nil }
        return title
    }
}
