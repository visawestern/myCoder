import Foundation
import SQLite

/// The two sources have separate durable identity kinds. A user-role row
/// cannot substitute for an original captured command or vice versa.
enum StrategyAcceptanceAuthority {
    case laterHuman(String), originalTask
}

struct StrategyAcceptanceProof: Equatable {
    let id: String
    let row: Int64
    let kind: String?
}


/// Internal exact append-only history codec; no acceptance authority or graph mutation lives here.
enum StrategyPlanHistory {
    /// - Input: exact append-only strategy history identity.
    /// - Output: one physical row or absence.
    /// - What: existing schema only; no implicit proposal from note text.
    /// - Dependencies: bounded binary lookup.
    static func read(id: String, prefix: String, on c: Connection) throws -> StrategyPlanGraph.Row? {
        try StrategyPlanGraph.rows(c, "SELECT \(try StrategyPlanGraph.exactProjection("rowid,id,project_id,entity_type,entity_id,action,payload,actor,created_at", types: "isssss?si")) FROM \(prefix)_spec_history WHERE id=? COLLATE BINARY LIMIT 2",
            [id], types: "isssss?si", limit: 1).first
    }

    /// - Input: complete host history record, no existing identity.
    /// - Output: committed physical row after exact readback.
    /// - What: trigger refusal/rewrite rolls back the enclosing transaction.
    /// - Dependencies: fresh SQL insertion and exact digest.
    static func append(id: String, root: String, entity: String, action: String, actor: String,
        payload: String, prefix: String, on c: Connection) throws -> Int64 {
        let row: StrategyPlanGraph.Row = [id, root, "spec_revision", entity, action, payload, actor, Int64(Date().timeIntervalSince1970)]
        try StrategyPlanGraph.insert(c, table: prefix + "_spec_history",
            columns: "id,project_id,entity_type,entity_id,action,payload,actor,created_at", rows: [row])
        guard let actual = try read(id: id, prefix: prefix, on: c),
              try StrategyPlanGraph.digest([[Array(actual.dropFirst())]]) == StrategyPlanGraph.digest([[row]])
        else { throw StrategyPlanError.stale }
        return try StrategyPlanGraph.integer(actual, 0)
    }

    /// - Input: typed proposal or accepted receipt.
    /// - Output: canonical encoding for exact persisted review payload.
    /// - What: not raw worker prose, with stable deterministic digest.
    /// - Dependencies: Foundation JSONEncoder.
    static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}
