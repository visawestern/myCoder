import Foundation
import MyCoderCore
import MyCoderStorage

/// Separate local metadata guidance for an actually admitted ordinary turn.
/// The scoped metadata lookup never substitutes a scope, selected skill,
/// tool contract or system prompt into the active dispatch.
package enum OrdinaryProjectMetadataShortlist {
    package struct Prepared: Sendable {
        fileprivate let bound: TaskGuidanceOwnerReceipt.Bound
        fileprivate let metadataScope: TaskGuidanceOwnerReceipt.Scope
        fileprivate let evidence: ProjectStackMetadataEvidence
        fileprivate let databaseID: ObjectIdentifier
        fileprivate let page: VersionedSkillTaskRelevancePage
        fileprivate let suggestions: [TaskGuidanceMetadataShortlist.Suggestion]
        package var verifiedStack: Data? { metadataScope.verifiedStack }
    }

    /// - Input: actual bound H05 human/shell, original task and its live prepared database.
    /// - Output: bounded stack-aware inert metadata or nil; no active scope replacement.
    /// - What: typed verifiedStack is derived only from exact current owned manifest evidence,
    ///   not prompt words alone; the independent metadata plan cannot be fed into dispatch.
    /// - Dependencies: exact existing-index lookup, scoped stack witness and metadata-only FTS.
    package static func prepare(bound: TaskGuidanceOwnerReceipt.Bound, proof: OrdinaryWireAuthoredProof,
        rawPrompt: String, database: DatabaseManager) throws -> Prepared? {
        let scope = bound.pending.scope
        guard !Task.isCancelled, scope.contextMode == .normal, scope.route.kind == .direct,
              bound.pending.human.origin == .human,
              PointSkillRecommendationProjection.digest(rawPrompt) == bound.pending.human.promptSHA256,
              let indexedRecords = try records(bound: bound, proof: proof, rawPrompt: rawPrompt, database: database),
              let evidence = ProjectStackMetadataEvidence.observe(projectRoot: scope.storedOwner.storedDirectory,
                  records: indexedRecords, prompt: rawPrompt),
              let metadataScope = typedMetadataScope(scope, evidence: evidence),
              let query = metadataQuery(scope: metadataScope, rawPrompt: rawPrompt),
              let page = try database.searchVersionedSkillsForTask(query, expectedGeneration: scope.storage.generation),
              page.query == query, !Task.isCancelled,
              let latest = try records(bound: bound, proof: proof, rawPrompt: rawPrompt, database: database),
              ProjectStackMetadataEvidence.observe(projectRoot: scope.storedOwner.storedDirectory,
                  records: latest, prompt: rawPrompt) == evidence,
              try database.isVersionedSkillTaskRelevanceCurrent(page) else { return nil }
        return .init(bound: bound, metadataScope: metadataScope, evidence: evidence,
            databaseID: ObjectIdentifier(database), page: page,
            suggestions: TaskGuidanceMetadataShortlist.suggestions(page: page, query: query))
    }

    /// - Input: original already active scope and one verified supported stack declaration.
    /// - Output: typed metadata-local scope with every other identity unchanged.
    /// - What: do not mutate or rebind the host's actual dispatch receipt.
    /// - Dependencies: TaskGuidanceOwnerReceipt.Scope.
    private static func typedMetadataScope(_ original: TaskGuidanceOwnerReceipt.Scope,
        evidence: ProjectStackMetadataEvidence) -> TaskGuidanceOwnerReceipt.Scope? {
        if original.verifiedStack != nil {
            // Actual engineering scopes already carry their physical witness. A label alone is not proof.
            return original.stackEvidence?.matchesPhysicalManifest(evidence) == true ? original : nil
        }
        return .init(owner: original.owner, backendProjectEpoch: original.backendProjectEpoch,
            backendChatEpoch: original.backendChatEpoch, bridge: original.bridge,
            storedOwner: original.storedOwner, storage: original.storage, contextMode: original.contextMode,
            agentMode: original.agentMode, route: original.route, stage: original.stage,
            verifiedStack: evidence.verifiedStack)
    }

    /// - Input: metadata-local typed scope and exact original authored prompt.
    /// - Output: exact task topics/declared stack query, or nil for ordinary conversation/uncertainty.
    /// - What: recommendation establishes applicability only; raw prompt supplies bounded literal topics,
    ///   imported summaries/bodies and model-facing active instructions are never selected.
    /// - Dependencies: TaskGuidanceCardPlan and VersionedSkillTaskRelevanceQuery.
    private static func metadataQuery(scope: TaskGuidanceOwnerReceipt.Scope,
                                      rawPrompt: String) -> VersionedSkillTaskRelevanceQuery? {
        guard let bytes = scope.verifiedStack, let stack = String(data: bytes, encoding: .utf8),
              Data(stack.utf8) == bytes else { return nil }
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: rawPrompt, mode: scope.agentMode,
            taskOwner: scope.owner, context: scope.stage, verifiedStack: stack)
        let recommendation = plan.receipt.recommendation
        switch recommendation.recommendedProfile {
        case .conversation, .brainstorm: return nil
        case .research, .deepResearch: break
        default:
            guard let hintStack = recommendation.catalogHint?.verifiedStack,
                  Data(hintStack.utf8) == bytes else { return nil }
        }
        guard let query = VersionedSkillTaskRelevanceQuery(taskText: rawPrompt, stack: stack,
            limit: TaskGuidanceMetadataShortlist.maximumSuggestions), query.terms.count >= 2 else { return nil }
        return query
    }

    /// - Input: actual H05 bound receipt, persisted authored proof and original literal.
    /// - Output: exact existing manifest metadata candidates, or nil for foreign/stale/cold project.
    /// - What: only this exact owned pair can inspect its already installed index's manifest paths.
    /// - Dependencies: Storage's read-only ordinary owner/index snapshot.
    private static func records(bound: TaskGuidanceOwnerReceipt.Bound, proof: OrdinaryWireAuthoredProof,
                                rawPrompt: String, database: DatabaseManager) throws -> [FileIndexRecord]? {
        let scope = bound.pending.scope
        guard let root = scope.owner.projectRoot, root == Data(scope.storedOwner.storedDirectory.utf8) else { return nil }
        return try database.readOrdinaryMetadataManifestRecords(proof: proof, owner: scope.storedOwner,
            expectedStorage: scope.storage, userID: bound.pending.human.rowID, assistantID: bound.assistantID,
            rawPrompt: rawPrompt)
    }

    /// - Input: opaque prepared metadata, physical H05 proof, current bound host/phase and exact text.
    /// - Output: inert visible local suggestions or nil on any current ownership or evidence change.
    /// - What: final external owner callback precedes exact project/manifest and visible-shelf checks;
    ///   never insert guidance into active model input and never grant tools.
    /// - Dependencies: current actual ordinary phase, retained scope, exact Storage read, visible FTS page.
    @MainActor package static func metadataForPublication(_ prepared: Prepared, proof: OrdinaryWireAuthoredProof,
        rawPrompt: String, database: DatabaseManager, turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
        current: () -> TaskGuidanceOwnerReceipt.Scope?) throws -> [TaskGuidanceMetadataShortlist.Suggestion]? {
        let original = prepared.bound.pending.scope
        guard !Task.isCancelled, phases.isActive(turn), !phases.isOrdinaryTerminalReserved(turn),
              turn.ordinaryWireAttemptID == prepared.bound.attemptID,
              turn.sessionID.map({ Data($0.utf8) }) == original.owner.sessionID,
              turn.assistantID.map({ Data($0.utf8) }) == prepared.bound.assistantID,
              current() == original, ObjectIdentifier(database) == prepared.databaseID,
              PointSkillRecommendationProjection.digest(rawPrompt) == prepared.bound.pending.human.promptSHA256,
              let records = try records(bound: prepared.bound, proof: proof, rawPrompt: rawPrompt, database: database),
              ProjectStackMetadataEvidence.observe(projectRoot: original.storedOwner.storedDirectory,
                  records: records, prompt: rawPrompt) == prepared.evidence,
              try database.isVersionedSkillTaskRelevanceCurrent(prepared.page), !Task.isCancelled else { return nil }
        return prepared.suggestions
    }
}
