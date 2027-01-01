import Foundation
import SQLite
import MyCoderCore

/// Durable display provenance only. It cannot mint acceptance authority or
/// revive a retired live route. Exact incarnation is deliberately required.
struct StrategyPlanStoredPresentationOwner: Codable, Sendable {
    let parentSessionID: String
    let sessionRowID: Int64
    let sessionCreation: Int64
    let sessionIncarnation: Int64
    let projectStableID: Data
    let projectCreation: Int64
    let projectRowID: Int64
    let namespaceStableID: String

    /// - Input: original recorded and currently prepared physical identities.
    /// - Output: equality only for the exact original parent and project.
    /// - What: refuse display after same-ID recreation, tracked route or namespace retirement.
    /// - Dependencies: durable incarnation and byte-sensitive labels.
    func matches(_ current: Self) -> Bool {
        parentSessionID.utf8.elementsEqual(current.parentSessionID.utf8)
            && sessionRowID == current.sessionRowID && sessionCreation == current.sessionCreation
            && sessionIncarnation == current.sessionIncarnation && projectStableID == current.projectStableID
            && projectCreation == current.projectCreation && projectRowID == current.projectRowID
            && namespaceStableID.utf8.elementsEqual(current.namespaceStableID.utf8)
    }
}

/// Read-only, independently reviewed candidate data, not an acceptance receipt.
package struct ReviewedStrategyPlanProposal: Sendable, Identifiable {
    package enum Status: Sendable, Equatable {
        case currentBase
        case historicalBase
    }

    package let id: String
    package let baseRevisionID: String
    package let baseVersion: Int64
    package let workerID: String
    package let verifierID: String
    package let candidateDigest: String
    package let change: StrategyPlanChange
    package let status: Status
}

package struct ReviewedStrategyPlanSnapshot: Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let proposals: [ReviewedStrategyPlanProposal]
    /// Actual committed project graph, only while its full physical receipt still matches.
    package let acceptedPlan: ReviewedAcceptedProjectPlan?
    /// The latest eight stored candidates are inspected; older history is not hydrated.
    package let hasOlderCandidates: Bool
}

extension DatabaseManager {
    /// - Input: captured exact saved chat scope, prepared project namespace and transaction.
    /// - Output: durable original physical owner for the reviewed proposal.
    /// - What: capture only existing registry, session and incarnation rows.
    /// - Dependencies: exact BINARY identifiers, verified incarnation and prepared storage.
    func strategyPlanPresentationOwner(_ scope: OrdinaryStoredHistoryScope, prefix: String,
                                       on c: Connection) throws -> StrategyPlanStoredPresentationOwner {
        let owner = scope.owner, root = owner.storedDirectory
        guard root.hasPrefix("/"), root != "/", !root.utf8.contains(0),
              owner.storedProjectID.utf8.elementsEqual(root.utf8),
              !owner.sessionID.isEmpty, !owner.sessionID.utf8.contains(0),
              prefix.utf8.elementsEqual(ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root).utf8),
              localCommandStorageStamp(on: c, expectedGeneration: scope.storage.generation) == scope.storage
        else { throw StrategyPlanError.stale }
        try RoutedSessionIncarnationSchema.verifyMetadata(on: c)
        let rows = try c.prepare("""
            SELECT s.rowid,s.created_at,i.incarnation,p.rowid,p.created_at,CAST(p.stable_id AS BLOB)
            FROM main.sessions s JOIN main.projects p ON p.id=s.project_id COLLATE BINARY
            JOIN main.routed_session_incarnation i ON i.session_id=CAST(s.id AS BLOB)
            WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY
              AND p.path=? COLLATE BINARY AND s.is_archived=0 AND p.archived_at IS NULL
              AND typeof(s.id)='text' AND typeof(s.project_id)='text' AND typeof(s.directory)='text'
              AND typeof(p.id)='text' AND typeof(p.path)='text' AND typeof(p.stable_id)='text'
            LIMIT 2
            """, owner.sessionID, root, root, root)
        guard let row = try rows.failableNext(), row.count == 6,
              let sessionRow = row[0] as? Int64, let sessionCreated = row[1] as? Int64,
              let incarnation = row[2] as? Int64, incarnation > 0,
              let projectRow = row[3] as? Int64, let projectCreated = row[4] as? Int64,
              let projectStable = row[5] as? Blob,
              let projectText = StrategyPlanGraph.decodedText(projectStable, maximum: 4_096), !projectText.isEmpty,
              try rows.failableNext() == nil else { throw StrategyPlanError.stale }
        let stable = try c.prepare("""
            SELECT CAST(value AS BLOB) FROM \(prefix)_project_metadata
            WHERE key='stable_id' COLLATE BINARY AND typeof(value)='text' LIMIT 2
            """)
        guard let identity = try stable.failableNext(), identity.count == 1,
              let blob = identity[0] as? Blob,
              let namespace = StrategyPlanGraph.decodedText(blob, maximum: 4_096), !namespace.isEmpty,
              try stable.failableNext() == nil else { throw StrategyPlanError.stale }
        return .init(parentSessionID: owner.sessionID, sessionRowID: sessionRow,
            sessionCreation: sessionCreated, sessionIncarnation: incarnation,
            projectStableID: Data(projectStable.bytes), projectCreation: projectCreated,
            projectRowID: projectRow, namespaceStableID: namespace)
    }

    /// - Input: exact previously captured saved chat/project and prepared generation.
    /// - Output: bounded typed proposal history for that original owner only.
    /// - What: one read-only snapshot; no schema initialization, approval or plan mutation.
    /// - Dependencies: original owner stamp, exact verifier digest and stored task evidence.
    package func readReviewedStrategyPlanProposals(scope: OrdinaryStoredHistoryScope,
        expectedOwner: ComposerLaunchStorageWitness? = nil) throws -> ReviewedStrategyPlanSnapshot {
        try lifecycleLock.withLock {
            guard let c = db,
                  localCommandStorageStamp(on: c, expectedGeneration: scope.storage.generation) == scope.storage
            else { throw StrategyPlanError.stale }
            var result: ReviewedStrategyPlanSnapshot?
            try c.transaction(.deferred) {
                if let expectedOwner {
                    guard try matchesComposerLaunchStorage(expectedOwner, owner: scope.owner, on: c)
                    else { throw StrategyPlanError.stale }
                }
                result = try readReviewedStrategyPlanSnapshot(scope, on: c)
            }
            guard let result, localCommandStorageStamp(on: c, expectedGeneration: scope.storage.generation) == scope.storage
            else { throw StrategyPlanError.stale }
            return result
        }
    }

    /// - Input: captured storage scope and retained read transaction.
    /// - Output: eight latest checked candidates, with explicit older-candidate indicator.
    /// - What: read only an existing project namespace and original chat, never raw report text.
    /// - Dependencies: BINARY project/chat filter, bounded JSON and immutable owner provenance.
    private func readReviewedStrategyPlanSnapshot(_ scope: OrdinaryStoredHistoryScope,
                                                   on c: Connection) throws -> ReviewedStrategyPlanSnapshot {
        let owner = scope.owner, root = owner.storedDirectory
        let empty = ReviewedStrategyPlanSnapshot(owner: owner, storage: scope.storage,
            proposals: [], acceptedPlan: nil, hasOlderCandidates: false)
        guard root.hasPrefix("/"), root != "/", !root.utf8.contains(0),
              owner.storedProjectID.utf8.elementsEqual(root.utf8),
              !owner.sessionID.isEmpty, !owner.sessionID.utf8.contains(0) else { return empty }
        let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
        let table = prefix + "_spec_history"
        guard try c.scalar("SELECT 1 FROM main.sqlite_master WHERE type='table' AND name=? COLLATE BINARY",
            table) != nil else { return empty }
        let current = try strategyPlanPresentationOwner(scope, prefix: prefix, on: c)
        let records = try StrategyPlanGraph.rows(c, """
            SELECT \(try StrategyPlanGraph.exactProjection("id,entity_id,payload", types: "sss"))
            FROM \(table)
            WHERE project_id=? COLLATE BINARY AND entity_type='spec_revision' COLLATE BINARY
              AND action='strategy_plan_proposed' COLLATE BINARY AND actor='orchestrator' COLLATE BINARY
              AND CASE WHEN typeof(payload)='text' AND length(CAST(payload AS BLOB))<=131072
                    AND json_valid(payload) THEN json_extract(payload,'$.presentationOwner.parentSessionID') END
                   = ? COLLATE BINARY
              AND CASE WHEN typeof(payload)='text' AND length(CAST(payload AS BLOB))<=131072
                    AND json_valid(payload) THEN json_type(payload,'$.verifiedCandidateDigest') END = 'text'
            ORDER BY created_at DESC,rowid DESC LIMIT 9
            """, [root, owner.sessionID], types: "sss", limit: 9)
        guard !records.isEmpty else { return empty }
        let graphIdentity = try currentReviewedGraphIdentity(prefix: prefix, root: root, on: c)
        var proposals: [ReviewedStrategyPlanProposal] = []
        var accepted: ReviewedAcceptedProjectPlan?
        for row in records.prefix(8) {
            if let reviewed = try reviewedStrategyProposal(row, current: current, graph: graphIdentity,
                                                            owner: owner, on: c) {
                proposals.append(reviewed.proposal)
                if accepted == nil, let graph = graphIdentity?.graph, let digest = graphIdentity?.digest {
                    accepted = try reviewedAcceptedProjectPlan(proposal: reviewed.proposal, record: reviewed.record,
                        graph: graph, graphDigest: digest, prefix: prefix, owner: owner, on: c)
                }
            }
        }
        return .init(owner: owner, storage: scope.storage, proposals: proposals, acceptedPlan: accepted,
                     hasOlderCandidates: records.count > 8)
    }

    private struct CurrentReviewedGraphIdentity {
        let revisionID: String
        let version: Int64
        let digest: Data
        let graph: StrategyPlanGraph
    }

    /// - Input: exact original project namespace and read snapshot.
    /// - Output: current graph fingerprint, or nil when no complete supported graph exists.
    /// - What: newly saved but undecomposed revisions make prior evidence historical, not current.
    /// - Dependencies: existing plan graph read; unexpected SQL failure remains explicit.
    private func currentReviewedGraphIdentity(prefix: String, root: String,
                                               on c: Connection) throws -> CurrentReviewedGraphIdentity? {
        do {
            let graph = try StrategyPlanGraph.load(c, prefix: prefix, root: root)
            return .init(revisionID: try StrategyPlanGraph.text(graph.revision, 1),
                version: try StrategyPlanGraph.integer(graph.revision, 3), digest: try graph.fingerprint(), graph: graph)
        } catch StrategyPlanError.invalidGraph {
            return nil
        } catch StrategyPlanError.stale {
            return nil
        }
    }

    /// - Input: bounded durable event, exact original owner and current graph.
    /// - Output: one validated typed candidate, or nil if provenance has retired.
    /// - What: never recreate an opaque approval token or infer authority from raw prose.
    /// - Dependencies: strict owner, digest and checked original task/child evidence.
    private func reviewedStrategyProposal(_ row: StrategyPlanGraph.Row, current: StrategyPlanStoredPresentationOwner,
        graph: CurrentReviewedGraphIdentity?, owner: OrdinaryStoredHistoryOwner,
        on c: Connection) throws -> (proposal: ReviewedStrategyPlanProposal, record: StrategyProposalRecord)? {
        let id = try StrategyPlanGraph.text(row, 0), baseID = try StrategyPlanGraph.text(row, 1)
        let raw = Data(try StrategyPlanGraph.text(row, 2).utf8)
        let record: StrategyProposalRecord
        let digest: String
        do {
            record = try JSONDecoder().decode(StrategyProposalRecord.self, from: raw)
            digest = try StrategyPlanCandidateProof.digest(record.change)
        } catch {
            return nil // Invalid historical payload is not independently reviewed typed data.
        }
        guard UUID(uuidString: id) != nil,
              record.presentationOwner.matches(current), record.baseRevisionID.utf8.elementsEqual(baseID.utf8),
              record.baseVersion > 0, record.baseDigest.count == 32, record.taskDigest.count == 32,
              let verified = record.verifiedCandidateDigest, verified.utf8.elementsEqual(digest.utf8),
              try currentReviewedStrategyTask(record, owner: owner, on: c) else { return nil }
        let isCurrent = graph.map {
            record.baseRevisionID.utf8.elementsEqual($0.revisionID.utf8)
                && record.baseVersion == $0.version && record.baseDigest == $0.digest
        } ?? false
        let proposal = ReviewedStrategyPlanProposal(id: id, baseRevisionID: baseID, baseVersion: record.baseVersion,
            workerID: record.workerID, verifierID: record.verifierID, candidateDigest: digest,
            change: record.change, status: isCurrent ? .currentBase : .historicalBase)
        return (proposal, record)
    }

    /// - Input: original typed proposal evidence, exact current parent and retained transaction.
    /// - Output: true only for the unchanged completed task and distinct owned done children.
    /// - What: recheck persisted evidence without reading any raw report or reconstructing consent.
    /// - Dependencies: exact physical task digest, expected-task and child identities.
    private func currentReviewedStrategyTask(_ record: StrategyProposalRecord, owner: OrdinaryStoredHistoryOwner,
                                               on c: Connection) throws -> Bool {
        guard UUID(uuidString: record.taskID) != nil,
              !record.workerID.isEmpty, !record.verifierID.isEmpty,
              !record.workerID.utf8.elementsEqual(record.verifierID.utf8) else { return false }
        let rows = try Self.strategyPlanPresentationTaskRows(taskID: record.taskID, sessionID: owner.sessionID, on: c)
        guard let task = rows.first, try StrategyPlanGraph.digest([rows]) == record.taskDigest,
              try StrategyPlanGraph.text(task, 5) == ExpectedTask.Status.done.rawValue,
              try StrategyPlanGraph.text(task, 10).utf8.elementsEqual(record.workerID.utf8),
              try StrategyPlanGraph.text(task, 11).utf8.elementsEqual(record.verifierID.utf8) else { return false }
        do {
            let worker = try strategyPlanPresentationChildIncarnation(record.workerID, owner: owner, on: c)
            let verifier = try strategyPlanPresentationChildIncarnation(record.verifierID, owner: owner, on: c)
            return worker == record.workerIncarnation && verifier == record.verifierIncarnation
        } catch StrategyPlanError.stale {
            return false
        }
    }

    /// - Input: exact task and parent session identifiers in the same transaction.
    /// - Output: all byte-exact task fields used by both durable writer and read presentation.
    /// - What: avoid divergence between original evidence digest and read-side checking.
    /// - Dependencies: one bounded physical expected-task row and strict projection.
    static func strategyPlanPresentationTaskRows(taskID: String, sessionID: String,
                                                 on c: Connection) throws -> [StrategyPlanGraph.Row] {
        let columns = "rowid,id,session_id,text,created_at,status,disposition,reason,target_files,conflict_files,child_session_id,verify_session_id,verify_required,finished_at,defer_trigger,files,images"
        let types = "isssiss?ss??iI?ss"
        return try StrategyPlanGraph.rows(c, """
            SELECT \(try StrategyPlanGraph.exactProjection(columns, types: types))
            FROM main.expected_tasks WHERE id=? COLLATE BINARY AND session_id=? COLLATE BINARY LIMIT 2
            """, [taskID, sessionID], types: types, limit: 1)
    }

    /// - Input: previously checked worker or verifier and exact parent project.
    /// - Output: its durable terminal physical incarnation, or explicit stale refusal.
    /// - What: deny a same-ID recreated child even if its new status is also done.
    /// - Dependencies: verified incarnation schema and exact parent/child SQL relationship.
    func strategyPlanPresentationChildIncarnation(_ child: String, owner: OrdinaryStoredHistoryOwner,
                                                   on c: Connection) throws -> Int64 {
        let rows = try c.prepare("""
            SELECT i.incarnation FROM main.sessions s
            JOIN main.routed_session_incarnation i ON i.session_id=CAST(s.id AS BLOB)
            WHERE s.id=? COLLATE BINARY AND s.parent_session_id=? COLLATE BINARY
              AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY
              AND s.is_archived=0 AND s.subagent_status='done' COLLATE BINARY LIMIT 2
            """, child, owner.sessionID, owner.storedProjectID, owner.storedDirectory)
        guard let row = try rows.failableNext(), row.count == 1, let token = row[0] as? Int64,
              token > 0, try rows.failableNext() == nil else { throw StrategyPlanError.stale }
        return token
    }

}

extension DatabaseBridge {
    /// - Input: captured exact project/chat scope and its already prepared DB.
    /// - Output: bounded reviewed proposal snapshot after cancellation/owner checks.
    /// - What: run read off the UI actor without creating any plan or authorizing actions.
    /// - Dependencies: retained DatabaseManager and checked continuation.
    package func prepareReviewedStrategyPlanProposals(scope: OrdinaryStoredHistoryScope,
        expectedOwner: ComposerLaunchStorageWitness? = nil) async throws -> ReviewedStrategyPlanSnapshot {
        try Task.checkCancellation()
        let manager = db
        let result: ReviewedStrategyPlanSnapshot = try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    continuation.resume(returning: try manager.readReviewedStrategyPlanProposals(scope: scope, expectedOwner: expectedOwner))
                }
                catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        guard manager.startupReadReceipt == scope.storage.generation else { throw StrategyPlanError.stale }
        return result
    }
}
