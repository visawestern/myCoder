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
        /// Only explicit manual task capture retains this already bound authored identity.
        fileprivate let manualAuthored: TaskGuidanceOwnerReceipt.AuthoredObservation?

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
            self.manualAuthored = nil
        }

        /// - Input: exact validated explicit manual task/provenance, database and query.
        /// - Output: private comparison receipt without the original body.
        /// - What: no additional task, permission, selected guide or installation.
        /// - Dependencies: manualCapture and exact authored identity.
        fileprivate init(guidance: TaskGuidanceCardPlan.Receipt, generation: DatabaseStartupReadReceipt,
                         catalogRevision: Int64, databaseIdentity: ObjectIdentifier,
                         query: VersionedSkillTaskRelevanceQuery,
                         manualAuthored: TaskGuidanceOwnerReceipt.AuthoredObservation) {
            self.guidance = guidance
            self.generation = generation
            self.catalogRevision = catalogRevision
            self.databaseIdentity = databaseIdentity
            self.query = query
            self.manualAuthored = manualAuthored
        }
    }

    /// - Input: explicit manual suggestion request, exact original authored text,
    ///   freshly retained scope, actual current bridge and canonical task plan.
    /// - Output: bounded task-specific metadata capture, or none on uncertainty.
    /// - What: reobserve one exact physical newest human row before assistant shell; no
    ///   history hydration, tool, body, note, prompt or installation. Future host must
    ///   invoke only on explicit manual action and freshly re-capture at publication.
    /// - Dependencies: bounded Storage human reader, owner receipt, actual catalog revision.
    @MainActor package static func captureManual(authored: TaskGuidanceOwnerReceipt.AuthoredObservation,
                                                 scope current: TaskGuidanceOwnerReceipt.Scope,
                                                 rawPrompt: String, plan: TaskGuidanceCardPlan.Plan,
                                                 bridge: DatabaseBridge) throws -> Capture? {
        let pending = authored.pending
        guard !Task.isCancelled, pending.human.origin == .human,
              ObjectIdentifier(bridge) == current.bridge,
              current.owner.databaseVisit == current.storage.generation.guidanceVisitIdentity,
              let userID = String(data: pending.human.rowID, encoding: .utf8),
              pending.matchesBeforeAdmission(scope: current, userID: userID, prompt: rawPrompt),
              let query = actualManualQuery(pending: pending, rawPrompt: rawPrompt, plan: plan)
        else { return nil }
        let database = bridge.db
        let observation = try database.readTaskGuidanceLatestHuman(owner: current.storedOwner,
            expectedStorage: current.storage, userID: userID, rawAuthoredText: rawPrompt)
        guard TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: current, observation: observation) == authored,
              let revision = try database.readCurrentVersionedSkillCatalogRevision(
                  expectedGeneration: current.storage.generation), revision >= 0,
              database.localCommandStorageStamp(expectedGeneration: current.storage.generation) == current.storage,
              !Task.isCancelled else { return nil }
        return .init(guidance: plan.receipt, generation: current.storage.generation,
            catalogRevision: revision, databaseIdentity: ObjectIdentifier(database), query: query,
            manualAuthored: authored)
    }

    /// - Input: exact pending owner, original request and canonical precomputed plan.
    /// - Output: specific bounded literal task query, never a generic fallback.
    /// - What: fixed profile only establishes applicability; actual task supplies search terms,
    ///   verified stack remains byte exact. Unknown/short/secret-bearing text is not searched.
    /// - Dependencies: TaskGuidanceCardPlan, VersionedSkillTaskRelevanceQuery.
    private static func actualManualQuery(pending: TaskGuidanceOwnerReceipt.Pending, rawPrompt: String,
                                          plan: TaskGuidanceCardPlan.Plan) -> VersionedSkillTaskRelevanceQuery? {
        let scope = pending.scope
        let stack = scope.verifiedStack.flatMap { String(data: $0, encoding: .utf8) }
        guard stack.map({ Data($0.utf8) }) == scope.verifiedStack,
              plan == TaskGuidanceCardPlan.prepare(latestHumanPrompt: rawPrompt, mode: scope.agentMode,
                  taskOwner: scope.owner, context: scope.stage, verifiedStack: stack),
              let hint = plan.receipt.recommendation.catalogHint else { return nil }
        switch plan.receipt.recommendation.recommendedProfile {
        case .conversation, .brainstorm: return nil
        case .research, .deepResearch: break
        case .projectArchitecture, .atomicTaskPlanning, .implementation, .repair, .testing, .codeReview:
            guard hint.verifiedStack.map({ Data($0.utf8) }) == scope.verifiedStack,
                  hint.verifiedStack != nil else { return nil }
        }
        guard let query = VersionedSkillTaskRelevanceQuery(taskText: rawPrompt, stack: hint.verifiedStack,
                  limit: maximumSuggestions), query.terms.count >= 2 else { return nil }
        return query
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
        return .init(capture: capture, page: page, suggestions: suggestions(page: page, query: capture.query))
    }

    /// - Input: actual verified metadata page and its exact bounded local query.
    /// - Output: at most five inert edition identities with observed match reasons.
    /// - What: no raw imported summary/body or selection, same projection for both manual and fixed hints.
    /// - Dependencies: exact source/version/digest and declared stack.
    package static func suggestions(page: VersionedSkillTaskRelevancePage,
                                    query: VersionedSkillTaskRelevanceQuery) -> [Suggestion] {
        guard page.query == query else { return [] }
        var suggestions: [Suggestion] = []
        for match in page.matches {
            guard suggestions.count < maximumSuggestions else { break }
            let hit = match.edition
            guard hit.isCurrent, match.hasMultipleTopics, let license = hit.licenseID, !license.isEmpty,
                  let edition = PointSkillRecommendationProjection.Edition(hit: hit),
                  query.stack.map({ stack in hit.stack?.contains(where: {
                      $0.utf8.elementsEqual(stack.utf8)
                  }) == true }) ?? true else { continue }
            // Reasons are fixed query terms actually matched by SQLite. A
            // fabricated or unrelated term may not become an observed reason.
            let matched = query.terms.filter { match.matchedTopics.contains($0) }
            guard matched == match.matchedTopics, matched.count >= 2 else { continue }
            suggestions.append(.init(edition: edition, title: safeTitle(hit.name),
                                     matchedTopics: matched, exactDeclaredStack: query.stack))
        }
        return suggestions
    }

    /// Explicit chooser search is not a saved human request: its user-entered
    /// task keywords and declared stack are separate local display inputs.
    package struct ChooserTaskMetadata: Sendable {
        fileprivate let receipt: ManualGuideChatPreviewReceipt
        fileprivate let page: VersionedSkillTaskRelevancePage
        fileprivate let suggestions: [Suggestion]
    }

    /// - Input: explicit chooser search field/declared stack and exact saved-chat chooser witness.
    /// - Output: opaque bounded metadata results or none, no body or selection.
    /// - What: same actual FTS query, current visible shelf, exact chooser write-stamp;
    ///   no implicit draft/history read or fabricated authored identity.
    /// - Dependencies: VersionedSkillTaskRelevanceQuery, ManualGuideChatPreviewReceipt.
    package static func prepareChooserTask(taskText: String, declaredStack: String,
                                          receipt: ManualGuideChatPreviewReceipt,
                                          database: DatabaseManager) throws -> ChooserTaskMetadata? {
        let generation = receipt.storage.generation
        guard !Task.isCancelled, !declaredStack.isEmpty,
              let query = VersionedSkillTaskRelevanceQuery(taskText: taskText, stack: declaredStack,
                  limit: maximumSuggestions), query.terms.count >= 2,
              try database.isManualGuideChatPreviewCurrent(receipt),
              let page = try database.searchVersionedSkillsForTask(query, expectedGeneration: generation),
              page.query == query, page.generation == generation,
              try database.isVersionedSkillTaskRelevanceCurrent(page),
              try database.isManualGuideChatPreviewCurrent(receipt), !Task.isCancelled else { return nil }
        return .init(receipt: receipt, page: page, suggestions: suggestions(page: page, query: query))
    }

    /// - Input: prepared opaque manual chooser page after the final owner callback.
    /// - Output: only exact local metadata still belonging to that chooser read snapshot.
    /// - What: check catalog/shelf and conservative exact chooser write-stamp again; no body or tool.
    /// - Dependencies: existing chooser admission and task relevance current check.
    package static func chooserMetadataForPublication(_ prepared: ChooserTaskMetadata,
                                                       database: DatabaseManager) throws -> [Suggestion]? {
        guard !Task.isCancelled, try database.isVersionedSkillTaskRelevanceCurrent(prepared.page),
              try database.isManualGuideChatPreviewCurrent(prepared.receipt) else { return nil }
        return prepared.suggestions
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
        guard ObjectIdentifier(database) == capture.databaseIdentity,
              database.startupReadReceipt == capture.generation else { return false }
        if let authored = capture.manualAuthored {
            return matchesManualAuthorship(authored, database: database)
        }
        return true
    }

    /// - Input: previously captured explicit manual authored identity and live database.
    /// - Output: exact newest physical row and initial display part still match.
    /// - What: repeat one bounded digest-only read after final caller callback, without retaining raw text.
    /// - Dependencies: shared latest-human Storage witness and owner receipt.
    private static func matchesManualAuthorship(_ authored: TaskGuidanceOwnerReceipt.AuthoredObservation,
                                                database: DatabaseManager) -> Bool {
        let pending = authored.pending
        let scope = pending.scope
        guard let userID = String(data: pending.human.rowID, encoding: .utf8) else { return false }
        do {
            let observation = try database.readTaskGuidanceLatestHuman(owner: scope.storedOwner,
                expectedStorage: scope.storage, userID: userID, authoredPromptSHA256: pending.human.promptSHA256)
            return TaskGuidanceOwnerReceipt.observePersistedHuman(pending, scope: scope, observation: observation) == authored
        } catch { return false }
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
