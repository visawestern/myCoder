import Foundation
import SQLite

extension StrategyPlanGraph {
    /// - Input: exact validated old graph and approved typed delta in a retained immediate transaction.
    /// - Output: fingerprint of the appended complete clone after semantic readback.
    /// - What: preserve old rows, require a valid new revision and exact graph before acceptance history.
    /// - Dependencies: graph clone/order and caller-owned transaction.
    func appendAcceptedClone(change: StrategyPlanChange, root: String, prefix: String, revisionID: String,
        version: Int64, baseRevisionID: String, now: Int64, on c: Connection) throws -> Data {
        let clone = try self.clone(change, root: root, revisionID: revisionID, now: now)
        let prior = try Self.text(self.revision, 4)
        let markdown = prior + "\n\n## Accepted strategy plan revision\n"
            + change.additions.map { "- [ ] \($0.key): \($0.title)" }.joined(separator: "\n")
        guard Self.validText(markdown, maximum: 262_144) else { throw StrategyPlanError.invalidGraph }
        let revision: Row = [revisionID, root, version, markdown,
            "User-accepted reviewed strategy proposal", "user_accepted_strategy", baseRevisionID, now]
        try Self.insert(c, table: prefix + "_spec_tz_revisions", columns: Self.revisionCols, rows: [revision])
        try Self.insert(c, table: prefix + "_spec_requirements", columns: Self.requirementCols, rows: clone.requirements)
        try Self.insert(c, table: prefix + "_spec_nodes", columns: Self.nodeCols, rows: clone.nodes)
        try Self.insert(c, table: prefix + "_spec_edges", columns: Self.edgeCols, rows: clone.edges)
        let expected = try Self.semantic(revision, clone.requirements, clone.nodes, clone.edges)
        let graph = try Self.load(c, prefix: prefix, root: root)
        guard try graph.semantic() == expected else { throw StrategyPlanError.stale }
        return try graph.fingerprint()
    }
}
