import Foundation
import SQLite

/// The exact committed project revision and its real stored graph nodes.
/// This is independent of chat execution steps, and grants no authority.
package struct ReviewedAcceptedProjectPlan: Sendable {
    package struct Node: Sendable, Identifiable {
        package let id: String
        package let key: String
        package let title: String
        package let detail: String
        package let status: String
        package let acceptanceCriteria: [String]
        package let unparsedCriteria: String?
        package let dependsOn: [String]
    }

    package let proposalID: String
    package let revisionID: String
    package let version: Int64
    package let requirementsCount: Int
    package let nodes: [Node]

    /// - Input: actual returned commit receipt for the original selected chat.
    /// - Output: equality to the exact reloaded durable revision, independent of replay flag.
    /// - What: use the DTO only to display the committed graph, never to accept it.
    /// - Dependencies: exact immutable receipt identifiers and version.
    package func matches(_ receipt: StrategyPlanAcceptanceReceipt) -> Bool {
        proposalID.utf8.elementsEqual(receipt.proposalID.utf8)
            && revisionID.utf8.elementsEqual(receipt.revisionID.utf8)
            && version == receipt.version
    }
}

extension DatabaseManager {
    /// - Input: already checked original proposal, current exact full graph and same read transaction.
    /// - Output: actual persisted accepted project graph only if all commit receipt facts match.
    /// - What: verify original-task acceptance history, same task physical row and latest graph fingerprint.
    /// - Dependencies: exact saved proposal provenance, StrategyPlanGraph and deterministic accepted history ID.
    func reviewedAcceptedProjectPlan(proposal: ReviewedStrategyPlanProposal, record: StrategyProposalRecord,
        graph: StrategyPlanGraph, graphDigest: Data, prefix: String, owner: OrdinaryStoredHistoryOwner,
        on c: Connection) throws -> ReviewedAcceptedProjectPlan? {
        let revisionID = try StrategyPlanGraph.text(graph.revision, 1)
        let version = try StrategyPlanGraph.integer(graph.revision, 3)
        guard record.baseVersion < Int64.max, version == record.baseVersion + 1,
              try StrategyPlanGraph.text(graph.revision, 6) == "user_accepted_strategy",
              let parent = graph.revision[7] as? String, parent.utf8.elementsEqual(proposal.baseRevisionID.utf8),
              try c.scalar("SELECT COUNT(*) FROM \(prefix)_spec_tz_revisions WHERE project_id=? COLLATE BINARY AND version=?",
                  owner.storedDirectory, version) as? Int64 == 1 else { return nil }
        guard let acceptance = try acceptedStrategyPresentationRecord(proposalID: proposal.id,
            revisionID: revisionID, prefix: prefix, root: owner.storedDirectory, on: c),
              acceptance.authorizationKind == "original_expected_task",
              acceptance.proposalID.utf8.elementsEqual(proposal.id.utf8),
              acceptance.revisionID.utf8.elementsEqual(revisionID.utf8),
              acceptance.humanID.utf8.elementsEqual(record.taskID.utf8),
              acceptance.graphDigest == graphDigest else { return nil }
        let task = try Self.strategyPlanPresentationTaskRows(taskID: record.taskID, sessionID: owner.sessionID, on: c)
        guard let first = task.first, try StrategyPlanGraph.integer(first, 0) == acceptance.humanRow,
              try StrategyPlanGraph.digest([task]) == record.taskDigest else { return nil }
        return .init(proposalID: proposal.id, revisionID: revisionID, version: version,
                     requirementsCount: graph.requirements.count, nodes: try graph.acceptedPresentationNodes())
    }

    /// - Input: deterministic accepted history identity, exact revision/project and transaction.
    /// - Output: recorded acceptance provenance, or nil without that existing record.
    /// - What: do not infer consent from human messages, model reports or proposed history.
    /// - Dependencies: existing bounded SQLite typed event and JSONDecoder.
    private func acceptedStrategyPresentationRecord(proposalID: String, revisionID: String, prefix: String,
        root: String, on c: Connection) throws -> StrategyAcceptanceRecord? {
        let rows = try StrategyPlanGraph.rows(c, """
            SELECT \(try StrategyPlanGraph.exactProjection("payload", types: "s"))
            FROM \(prefix)_spec_history
            WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY AND entity_id=? COLLATE BINARY
              AND entity_type='spec_revision' COLLATE BINARY AND action='strategy_plan_accepted' COLLATE BINARY
              AND actor='user' COLLATE BINARY AND typeof(payload)='text' AND length(CAST(payload AS BLOB))<=16384
            LIMIT 2
            """, ["strategy-accepted-" + proposalID, root, revisionID], types: "s", limit: 1)
        guard let row = rows.first else { return nil }
        do { return try JSONDecoder().decode(StrategyAcceptanceRecord.self, from: Data(StrategyPlanGraph.text(row, 0).utf8)) }
        catch { return nil } // Malformed history is not a checked accepted graph.
    }
}

extension StrategyPlanGraph {
    /// - Input: actual accepted graph already matched to its complete physical fingerprint.
    /// - Output: every real node in persisted topological order and every exact dependency.
    /// - What: project typed stored data only; no generated execution steps or new SQL.
    /// - Dependencies: validated graph rows, exact byte IDs and edge membership.
    func acceptedPresentationNodes() throws -> [ReviewedAcceptedProjectPlan.Node] {
        let keys = try nodes.map { (Data(try Self.text($0, 1).utf8), try Self.text($0, 4)) }
        guard Set(keys.map(\.0)).count == keys.count,
              Set(keys.map { Data($0.1.utf8) }).count == keys.count else { throw StrategyPlanError.invalidGraph }
        let keyByID = Dictionary(uniqueKeysWithValues: keys)
        var deps: [Data: [String]] = [:]
        for edge in edges {
            let from = Data(try Self.text(edge, 3).utf8), to = Data(try Self.text(edge, 4).utf8)
            guard keyByID[from] != nil, let required = keyByID[to] else { throw StrategyPlanError.invalidGraph }
            deps[from, default: []].append(required)
        }
        let ordered = try nodes.sorted {
            let left = try Self.integer($0, 9), right = try Self.integer($1, 9)
            if left != right { return left < right }
            return try Self.text($0, 1).utf8.lexicographicallyPrecedes(Self.text($1, 1).utf8)
        }
        return try ordered.map { row in
            let id = try Self.text(row, 1)
            let criteria = Self.acceptedCriteria(row[10] as? String)
            return .init(id: id, key: try Self.text(row, 4), title: try Self.text(row, 5), detail: try Self.text(row, 6),
                status: try Self.text(row, 8), acceptanceCriteria: criteria.values, unparsedCriteria: criteria.raw,
                dependsOn: (deps[Data(id.utf8)] ?? []).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) })
        }
    }

    /// - Input: exact stored optional acceptance criteria JSON text.
    /// - Output: actual string list, or literal raw text when historic JSON is not a list.
    /// - What: never silently convert an unparsed nonempty value to missing criteria.
    /// - Dependencies: Foundation JSONDecoder.
    private static func acceptedCriteria(_ raw: String?) -> (values: [String], raw: String?) {
        guard let raw else { return ([], nil) }
        do { return (try JSONDecoder().decode([String].self, from: Data(raw.utf8)), nil) }
        catch { return ([], raw) }
    }
}
