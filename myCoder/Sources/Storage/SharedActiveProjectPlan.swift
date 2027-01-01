import Foundation
import SQLite

/// Current versioned project checklist; this chat owns the read, not the graph.
/// No originating proposal, task, worker, verifier, private history or write receipt is included.
package struct SharedActiveProjectPlanSnapshot: Sendable {
    package enum Provenance: Sendable, Equatable {
        case noRevision
        case currentRevision
        case acceptedReceiptMatched
        case acceptedGraphChanged
        case acceptedReceiptUnavailable
    }

    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let revisionID: String?
    package let version: Int64?
    package let items: [TaskGuidanceStoredReviewPlan.Item]
    package let provenance: Provenance
}

extension DatabaseManager {
    /// - Input: exact project's computed namespace and same retained read connection.
    /// - Output: true only for entirely absent namespace objects, including tables, views, indexes and triggers.
    /// - What: a genuinely cold registered project has no plan, without reading or creating schema.
    /// - Dependencies: exact catalog lookup; partial existing namespaces still use the strict reader.
    func sharedPlanNamespaceIsAbsent(prefix: String, on c: Connection) throws -> Bool {
        let namePrefix = prefix + "_", length = namePrefix.utf8.count
        return try c.scalar("""
            SELECT count(*) FROM main.sqlite_master
            WHERE substr(name,1,?)=? COLLATE BINARY OR substr(tbl_name,1,?)=? COLLATE BINARY
            """, Int64(length), namePrefix, Int64(length), namePrefix) as? Int64 == 0
    }

    /// - Input: current exact project revision header and its retained read connection.
    /// - Output: whether the persisted acceptance fingerprint still matches, or a bounded non-authorizing label.
    /// - What: classify the current project's graph without inspecting the originating chat or exposing private evidence.
    /// - Dependencies: deterministic accepted event identity and the persisted graph fingerprint.
    func sharedProjectPlanProvenance(revisionID: String?, source: String?, root: String,
                                     prefix: String, on c: Connection) -> SharedActiveProjectPlanSnapshot.Provenance {
        guard let revisionID else { return .noRevision }
        guard source?.utf8.elementsEqual("user_accepted_strategy".utf8) == true else { return .currentRevision }
        do {
            let rows = try StrategyPlanGraph.rows(c, """
                SELECT CASE WHEN typeof(id)='text' AND length(CAST(id AS BLOB))<=1024 THEN CAST(id AS BLOB) END,
                       CASE WHEN typeof(payload)='text' AND length(CAST(payload AS BLOB))<=16384 THEN CAST(payload AS BLOB) END
                FROM main.\(prefix)_spec_history
                WHERE project_id=? COLLATE BINARY AND entity_id=? COLLATE BINARY
                  AND entity_type='spec_revision' COLLATE BINARY AND action='strategy_plan_accepted' COLLATE BINARY
                  AND actor='user' COLLATE BINARY
                LIMIT 2
                """, [root, revisionID], types: "ss", limit: 1)
            guard let row = rows.first else { return .acceptedReceiptUnavailable }
            let id = try StrategyPlanGraph.text(row, 0)
            let record = try JSONDecoder().decode(StrategyAcceptanceRecord.self,
                from: Data(StrategyPlanGraph.text(row, 1).utf8))
            guard UUID(uuidString: record.proposalID) != nil, !record.humanID.isEmpty,
                  record.humanRow > 0, record.graphDigest.count == 32,
                  id.utf8.elementsEqual(("strategy-accepted-" + record.proposalID).utf8),
                  record.revisionID.utf8.elementsEqual(revisionID.utf8),
                  record.authorizationKind == "original_expected_task" || record.authorizationKind == nil
            else { return .acceptedReceiptUnavailable }
            let graph = try StrategyPlanGraph.load(c, prefix: prefix, root: root, expectedLatestRevisionID: revisionID)
            return try graph.fingerprint() == record.graphDigest ? .acceptedReceiptMatched : .acceptedGraphChanged
        } catch {
            // The current checklist remains useful even when a historical receipt cannot be rechecked.
            return .acceptedReceiptUnavailable
        }
    }
}

extension DatabaseBridge {
    /// - Input: this presentation's captured exact saved chat/project scope.
    /// - Output: its current shared project graph, without originating chat data.
    /// - What: read off the presentation actor and reject cancellation/storage retirement after await.
    /// - Dependencies: retained manager, prepared storage and checked continuation.
    package func prepareSharedActiveProjectPlan(scope: OrdinaryStoredHistoryScope,
        expectedOwner: ComposerLaunchStorageWitness? = nil) async throws -> SharedActiveProjectPlanSnapshot {
        try Task.checkCancellation()
        let manager = db
        let result: SharedActiveProjectPlanSnapshot = try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    continuation.resume(returning: try manager.readSharedActiveProjectPlan(scope: scope, expectedOwner: expectedOwner))
                }
                catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        guard manager.startupReadReceipt == scope.storage.generation else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }
        return result
    }
}
