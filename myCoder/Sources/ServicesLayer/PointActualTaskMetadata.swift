import Foundation
import MyCoderCore
import MyCoderStorage

/// Read-only recommendations from the actual authored project turn.
/// No imported body, guide selection, installation, provider, or tool authority.
@MainActor
package enum PointActualTaskMetadata {
    /// - Input: exact draft text and existing point/orchestrator agent mode.
    /// - Output: eligibility to offer a local metadata-only toggle, never a selected guide or verified stack.
    /// - What: require affirmative task-specific engineering/research intent. A short unambiguous
    ///   technical repair without a named language may offer metadata, but must later prove a
    ///   live project family; ambiguous ordinary conversation and command syntax cannot opt in.
    /// - Dependencies: conservative task profile and bounded existing literal task vocabulary.
    package static func isDraftEligible(prompt: String, mode: ContextMode, agentMode: AgentMode) -> Bool {
        guard mode != .normal, let words = ReviewedLocalReferenceTopic.taskWords(prompt),
              let query = VersionedSkillTaskRelevanceQuery(taskText: prompt), query.terms.count >= 2
        else { return false }
        let profile = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: agentMode,
            isSoftwareProject: true).recommendedProfile
        switch profile {
        case .brainstorm: return false
        case .conversation:
            // No broadened execution profile. These are exact metadata-only
            // engineering task phrases; a modifier/retraction falls outside.
            guard agentMode == .build || agentMode == .plan else { return false }
            let concise = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let bare = concise.hasSuffix(".") ? String(concise.dropLast()) : concise
            let engineering = ["cursor pagination", "socket timeout", "cache invalidation", "race condition",
                               "memory leak", "query performance", "thread safety", "dependency graph"]
            return ["fix", "debug", "repair", "review", "test", "implement", "refactor", "research"]
                .contains { verb in engineering.contains { topic in bare == verb + " " + topic } }
        case .research, .deepResearch:
            let technical = Set(["code", "api", "compiler", "database", "network", "protocol", "swift", "rust",
                                 "python", "go", "react", "typescript", "sql", "архитектура", "код", "бд"])
            return !technical.isDisjoint(with: words)
        default: return true
        }
    }

    /// - Input: exact captured project root, its existing index and original task.
    /// - Output: live verified family label only; no installed-version claim.
    /// - What: compatibility wrapper for the same exact owned stack observation.
    /// - Dependencies: ProjectStackMetadataEvidence.
    package static func observedStack(projectRoot: String, records: [FileIndexRecord], prompt: String) -> String? {
        ProjectStackMetadataEvidence.observe(projectRoot: projectRoot, records: records, prompt: prompt)?.verifiedStack
    }

    /// - Input: the admitted exact project evidence and current task/mode.
    /// - Output: bounded literal metadata query with the verified stack, or nil.
    /// - What: typed profile hint must agree with observed stack; no active plan or tool mutation.
    /// - Dependencies: draft eligibility, TaskGuidanceProfileSelection and VersionedSkillTaskRelevanceQuery.
    private static func query(prompt: String, mode: ContextMode, agentMode: AgentMode,
                              evidence: ProjectStackMetadataEvidence) -> VersionedSkillTaskRelevanceQuery? {
        guard isDraftEligible(prompt: prompt, mode: mode, agentMode: agentMode) else { return nil }
        let recommendation = TaskGuidanceProfileSelection.recommend(latestHumanPrompt: prompt, mode: agentMode,
            isSoftwareProject: true, verifiedStack: evidence.verifiedStack)
        switch recommendation.recommendedProfile {
        case .brainstorm: return nil
        case .conversation, .research, .deepResearch: break
        default:
            guard recommendation.catalogHint?.verifiedStack?.utf8.elementsEqual(evidence.verifiedStack.utf8) == true
            else { return nil }
        }
        guard let query = VersionedSkillTaskRelevanceQuery(taskText: prompt, stack: evidence.verifiedStack,
            limit: PointSkillRecommendationProjection.maximumRecommendations), query.terms.count >= 2 else { return nil }
        return query
    }

    /// Local-only preparation; visible metadata is published only after the
    /// outer composer's final owner callback and a fresh saved-row/shelf check.
    package struct Prepared {
        fileprivate let owner: PointSkillRecommendationProjection.Owner
        fileprivate let evidence: ProjectStackMetadataEvidence
        fileprivate let human: HumanWitness
        fileprivate let page: VersionedSkillTaskRelevancePage
        fileprivate let suggestions: [PointRequestSnapshot.Guide]
    }

    fileprivate struct HumanWitness: Equatable, Sendable {
        let owner: OrdinaryStoredHistoryOwner
        let storage: LocalCommandStorageStamp
        let rowID: Int64
        let createdAtSeconds: Int64
        let finished: Bool
        let textPartID: Data
        let metadataDigest: String?

        init?(_ value: TaskGuidanceStoredHumanObservation) {
            guard value.parts.count == 1, let part = value.parts.first else { return nil }
            owner = value.owner
            storage = value.storage
            rowID = value.rowID
            createdAtSeconds = value.createdAtSeconds
            finished = value.record.isFinished
            textPartID = Data(part.id.utf8)
            metadataDigest = value.record.metadata.map(PointSkillRecommendationProjection.digest)
        }
    }

    /// - Input: current saved point/orchestrator owner, original text, optional predecessor and index.
    /// - Output: up to five exact, actionable-only-by-human metadata suggestions with observed topic reasons.
    /// - What: verify the newest actual human row before/after retrieval and exact current catalog/shelf;
    ///   use task classification only for applicability and literal original task bytes for the query.
    /// - Dependencies: scoped SQLite read witnesses, bounded family observation and metadata-only SQL.
    package static func prepareRecommendations(prompt: String, agentMode: AgentMode, storedScope: OrdinaryStoredHistoryScope?,
                                         records: [FileIndexRecord], owner: PointSkillRecommendationProjection.Owner,
                                         database: DatabaseManager, current: () -> PointSkillRecommendationProjection.Owner?)
        throws -> Prepared? {
        guard !Task.isCancelled, current() == owner, owner.matchesPrompt(prompt),
              isDraftEligible(prompt: prompt, mode: owner.mode, agentMode: agentMode) else { return nil }
        let firstRead = try database.readPointEditorialLatestHuman(scope: owner.scope, expectedGeneration: owner.generation,
            userID: owner.userID, rawAuthoredText: prompt)
        guard let first = HumanWitness(firstRead),
              storedScope.map({ $0.owner == first.owner && $0.storage == first.storage }) ?? true,
              let evidence = ProjectStackMetadataEvidence.observe(projectRoot: owner.scope.projectRoot,
                  records: records, prompt: prompt),
              let query = query(prompt: prompt, mode: owner.mode, agentMode: agentMode, evidence: evidence),
              let page = try database.searchVersionedSkillsForTask(query, expectedGeneration: owner.generation),
              page.catalogRevision == owner.catalogRevision, page.query == query,
              current() == owner, !Task.isCancelled,
              ProjectStackMetadataEvidence.observe(projectRoot: owner.scope.projectRoot, records: records,
                  prompt: prompt) == evidence else { return nil }
        let last = try database.readPointEditorialLatestHuman(scope: owner.scope, expectedGeneration: owner.generation,
            userID: owner.userID, rawAuthoredText: prompt)
        guard HumanWitness(last) == first, try database.isVersionedSkillTaskRelevanceCurrent(page) else { return nil }
        let stack = evidence.verifiedStack
        let suggestions: [PointRequestSnapshot.Guide] = page.matches.compactMap { match in
            let hit = match.edition
            guard hit.isCurrent, match.hasMultipleTopics, hit.licenseID?.isEmpty == false,
                  hit.stack?.contains(where: { $0.utf8.elementsEqual(stack.utf8) }) == true,
                  let edition = PointSkillRecommendationProjection.Edition(hit: hit),
                  !hit.name.isEmpty, PointTaskEvent.excerpt(hit.name).utf8.elementsEqual(hit.name.utf8)
            else { return nil }
            let source = edition.sourceOrigin + "/" + edition.sourceLocator
            guard PointTaskEvent.excerpt(source).utf8.elementsEqual(source.utf8) else { return nil }
            return .init(id: edition.guideID, version: edition.versionLabel, title: hit.name, source: source,
                revision: edition.sourceRevision, status: .metadata, editionSHA256: edition.bodySHA256,
                declaredStack: stack, matchedTopics: match.matchedTopics.map(\.token))
        }
        return .init(owner: owner, evidence: evidence, human: first, page: page, suggestions: suggestions)
    }

    /// - Input: the exact captured metadata page and the outer caller's freshly observed owner.
    /// - Output: local inert suggestions only if live stack, latest physical user and shelf still agree.
    /// - What: the last external owner callback precedes these checks; no later callback can
    ///   revive a hidden/restored edition or replace the human row before local publication.
    /// - Dependencies: exact scoped file observation and query-only SQLite witnesses.
    package static func metadataForPublication(_ prepared: Prepared, prompt: String, records: [FileIndexRecord],
                                               database: DatabaseManager,
                                               currentOwner: PointSkillRecommendationProjection.Owner?) throws
        -> [PointRequestSnapshot.Guide]? {
        guard !Task.isCancelled, currentOwner == prepared.owner, prepared.owner.matchesPrompt(prompt),
              ProjectStackMetadataEvidence.observe(projectRoot: prepared.owner.scope.projectRoot,
                records: records, prompt: prompt) == prepared.evidence else { return nil }
        let latest = try database.readPointEditorialLatestHuman(scope: prepared.owner.scope,
            expectedGeneration: prepared.owner.generation, userID: prepared.owner.userID, rawAuthoredText: prompt)
        guard HumanWitness(latest) == prepared.human,
              try database.isVersionedSkillTaskRelevanceCurrent(prepared.page), !Task.isCancelled else { return nil }
        return prepared.suggestions
    }

    /// - Input: original text/owner and exact live witnesses for a direct bounded metadata observation.
    /// - Output: verified local recommendations, never a body or a guide action.
    /// - What: shared two-stage preparation and publication, also available to independent service fixtures.
    /// - Dependencies: prepareRecommendations, metadataForPublication.
    package static func recommendations(prompt: String, agentMode: AgentMode, storedScope: OrdinaryStoredHistoryScope?,
                                         records: [FileIndexRecord], owner: PointSkillRecommendationProjection.Owner,
                                         database: DatabaseManager, current: () -> PointSkillRecommendationProjection.Owner?)
        throws -> [PointRequestSnapshot.Guide] {
        guard let prepared = try prepareRecommendations(prompt: prompt, agentMode: agentMode,
            storedScope: storedScope, records: records, owner: owner, database: database, current: current)
        else { return [] }
        return try metadataForPublication(prepared, prompt: prompt, records: records,
            database: database, currentOwner: current()) ?? []
    }
}
