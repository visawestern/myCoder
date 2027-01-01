import Foundation
import CryptoKit
import SQLite
import MyCoderCore

/// Existing spec namespace only. All reads/writes use the caller's retained
/// transaction; this is deliberately not a second plan store.
struct StrategyPlanGraph {
    typealias Row = [Binding?]
    let revision: Row
    let requirements: [Row]
    let nodes: [Row]
    let edges: [Row]
    let links: [Row]

    static let revisionCols = "id,project_id,version,content_markdown,summary,source,parent_revision_id,created_at"
    static let requirementCols = "id,project_id,revision_id,external_key,title,description,priority,status,acceptance_criteria,created_at,updated_at"
    static let nodeCols = "id,project_id,revision_id,external_key,title,description,kind,status,sort_order,acceptance_criteria,created_at,updated_at"
    static let edgeCols = "id,project_id,from_node_id,to_node_id,kind,created_at"
    static let linkCols = "id,project_id,node_id,session_id,state,created_at,updated_at"

    /// - Input: exact registered namespace and requested/latest specification.
    /// - Output: bounded exact physical graph on the same connection.
    /// - What: read existing rows, reject foreign edges/links and malformed shapes.
    /// - Dependencies: existing immutable spec tables, SQLite.
    static func load(_ c: Connection, prefix p: String, root: String, revisionID: String? = nil,
                     expectedLatestRevisionID: String? = nil) throws -> Self {
        let suffix = revisionID == nil ? "ORDER BY version DESC LIMIT 1" : "AND id=? COLLATE BINARY LIMIT 2"
        var args: [Binding?] = [root]
        if let revisionID { args.append(revisionID) }
        let revisions = try rows(c, "SELECT \(try exactProjection("rowid," + revisionCols, types: "issis?s?i")) FROM \(p)_spec_tz_revisions WHERE project_id=? COLLATE BINARY \(suffix)",
            args, types: "issis?s?i", limit: 1)
        guard let revision = revisions.first else { throw StrategyPlanError.stale }
        let id = try text(revision, 1)
        if let expectedLatestRevisionID, !id.utf8.elementsEqual(expectedLatestRevisionID.utf8) {
            // A newer revision retires the original review even before its decomposition is populated.
            throw StrategyPlanError.stale
        }
        let req = try rows(c, "SELECT \(try exactProjection("rowid," + requirementCols, types: "issssssss?ii")) FROM \(p)_spec_requirements WHERE revision_id=? COLLATE BINARY ORDER BY id COLLATE BINARY",
            [id], types: "issssssss?ii", limit: 128)
        let nodes = try rows(c, "SELECT \(try exactProjection("rowid," + nodeCols, types: "issssssssi?ii")) FROM \(p)_spec_nodes WHERE revision_id=? COLLATE BINARY ORDER BY id COLLATE BINARY",
            [id], types: "issssssssi?ii", limit: 128)
        let edges = try rows(c, "SELECT \(try exactProjection("rowid," + edgeCols, types: "isssssi")) FROM \(p)_spec_edges WHERE from_node_id IN (SELECT id FROM \(p)_spec_nodes WHERE revision_id=? COLLATE BINARY) OR to_node_id IN (SELECT id FROM \(p)_spec_nodes WHERE revision_id=? COLLATE BINARY) ORDER BY id COLLATE BINARY",
            [id, id], types: "isssssi", limit: 512)
        let links = try rows(c, "SELECT \(try exactProjection("rowid," + linkCols, types: "isssssii")) FROM \(p)_spec_node_sessions WHERE node_id IN (SELECT id FROM \(p)_spec_nodes WHERE revision_id=? COLLATE BINARY) ORDER BY id COLLATE BINARY",
            [id], types: "isssssii", limit: 256)
        let ids = try Set(nodes.map { Data(try text($0, 1).utf8) })
        guard !nodes.isEmpty, ids.count == nodes.count,
              try (req + nodes + edges + links).allSatisfy({ try text($0, 2).utf8.elementsEqual(root.utf8) }),
              try edges.allSatisfy({ try ids.contains(Data(text($0, 3).utf8)) && ids.contains(Data(text($0, 4).utf8)) && text($0, 5) == "depends_on" }),
              try links.allSatisfy({ try ids.contains(Data(text($0, 3).utf8)) })
        else { throw StrategyPlanError.invalidGraph }
        return .init(revision: revision, requirements: req, nodes: nodes, edges: edges, links: links)
    }

    /// - Input: internal column names and exact expected SQLite types.
    /// - Output: text projected as raw BLOB only when its original storage class is TEXT.
    /// - What: avoid SQLite.swift's C-string conversion losing embedded NUL or invalid UTF-8.
    /// - Dependencies: exact internal column names, SQLite typeof/CAST.
    static func exactProjection(_ columns: String, types: String) throws -> String {
        let names = columns.split(separator: ",").map(String.init)
        guard names.count == types.count, names.allSatisfy({ name in
            !name.isEmpty && name.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
            }
        }) else { throw StrategyPlanError.invalidGraph }
        return zip(names, types).map { name, type in
            if type == "s" || type == "?" {
                return "CASE WHEN typeof(\(name))='text' THEN CAST(\(name) AS BLOB) WHEN \(name) IS NULL THEN NULL ELSE 1 END"
            }
            return name
        }.joined(separator: ",")
    }

    /// - Input: raw SQLite TEXT bytes and maximum size.
    /// - Output: exact UTF-8 string, nil for loss, NUL or oversized values.
    /// - What: no C-string truncation, replacement character repair or normalization.
    /// - Dependencies: SQLite Blob and Foundation strict UTF-8 decoding.
    static func decodedText(_ blob: Blob, maximum: Int = 262_144) -> String? {
        guard blob.bytes.count <= maximum, !blob.bytes.contains(0),
              let value = String(bytes: blob.bytes, encoding: .utf8),
              value.utf8.elementsEqual(blob.bytes) else { return nil }
        return value
    }

    /// - Input: SQL projected by exactProjection and expected row shape; i=integer, s=text, ?=optional text.
    /// - Output: bounded rows with physical rowid and validated original byte representations.
    /// - What: reject unexpected storage classes, malformed UTF-8, NUL and oversized text.
    /// - Dependencies: exactProjection, strict Blob decoding and SQLite statement.
    static func rows(_ c: Connection, _ sql: String, _ arguments: [Binding?], types: String,
                     limit: Int) throws -> [Row] {
        let statement = try c.prepare(sql, arguments)
        var output: [Row] = []
        var bytes = 0
        while let row = try statement.failableNext() {
            guard output.count < limit, row.count == types.count else { throw StrategyPlanError.invalidGraph }
            var decoded: Row = []
            for (cell, type) in zip(row, types) {
                if (type == "i" || type == "I"), cell is Int64 {
                    decoded.append(cell)
                    continue
                }
                if (type == "I" || type == "?"), cell == nil {
                    decoded.append(nil)
                    continue
                }
                guard (type == "s" || type == "?"), let blob = cell as? Blob,
                      let value = decodedText(blob) else { throw StrategyPlanError.invalidGraph }
                bytes += blob.bytes.count
                guard bytes <= 2_097_152 else { throw StrategyPlanError.invalidGraph }
                decoded.append(value)
            }
            output.append(decoded)
        }
        return output
    }

    /// - Input: one validated text cell.
    /// - Output: text or refusal.
    /// - What: do not normalize owner or graph keys.
    /// - Dependencies: stored SQLite String.
    static func text(_ row: Row, _ index: Int) throws -> String {
        guard row.indices.contains(index), let value = row[index] as? String else { throw StrategyPlanError.invalidGraph }
        return value
    }

    /// - Input: one validated integer cell.
    /// - Output: integer or refusal.
    /// - What: never coerce a string/nil version or sort order.
    /// - Dependencies: stored SQLite Int64.
    static func integer(_ row: Row, _ index: Int) throws -> Int64 {
        guard row.indices.contains(index), let value = row[index] as? Int64 else { throw StrategyPlanError.invalidGraph }
        return value
    }

    /// - Input: original exact SQLite values in stable order.
    /// - Output: byte-sensitive digest with distinct integer/text/null encodings.
    /// - What: Unicode-equivalent but byte-distinct strings and physical replacements differ.
    /// - Dependencies: JSONEncoder, SHA256.
    static func digest(_ groups: [[Row]]) throws -> Data {
        let representation = try groups.map { rows in
            try rows.map { row in
                try row.map { cell -> String in
                    if let number = cell as? Int64 { return "i:\(number)" }
                    if let string = cell as? String { return "s:" + Data(string.utf8).base64EncodedString() }
                    if cell == nil { return "n" }
                    throw StrategyPlanError.invalidGraph
                }
            }
        }
        return Data(SHA256.hash(data: try JSONEncoder().encode(representation)))
    }

    /// - Input: the original captured graph.
    /// - Output: exact row-and-value digest.
    /// - What: pin original revision, requirements, nodes, dependencies and historical session links.
    /// - Dependencies: digest.
    func fingerprint() throws -> Data { try Self.digest([[revision], requirements, nodes, edges, links]) }

    /// - Input: current captured graph and typed user-reviewed delta.
    /// - Output: deterministic topological order of existing and added task keys.
    /// - What: only add pending work and dependencies; never remove completed work or constraints.
    /// - Dependencies: exact keys, existing dependencies and bounded DAG checks.
    func order(_ change: StrategyPlanChange) throws -> [String] {
        let keys = try nodes.map { try Self.text($0, 4) }
        let states = try nodes.map { try Self.text($0, 8) }
        let ids = try nodes.map { try Self.text($0, 1) }
        let sorted = try nodes.sorted {
            let left = try Self.integer($0, 9), right = try Self.integer($1, 9)
            if left == right { return try Self.text($0, 4) < Self.text($1, 4) }
            return left < right
        }.map { try Self.text($0, 4) }
        guard keys.allSatisfy(Self.validKey), ids.allSatisfy(Self.validKey),
              Set(keys).count == keys.count, Set(ids).count == ids.count,
              states.allSatisfy({ ["done", "skipped", "pending", "failed", "blocked"].contains($0) }),
              try links.allSatisfy({ ["done", "completed", "failed", "cancelled", "closed", "skipped"].contains(try Self.text($0, 5)) }),
              !change.additions.isEmpty, change.additions.count <= 16, change.prerequisites.count <= 32,
              nodes.count + change.additions.count <= 128
        else { throw StrategyPlanError.invalidGraph }
        let added = change.additions.map(\.key)
        let all = sorted + added
        guard added.allSatisfy(Self.validKey), Set(all).count == all.count else { throw StrategyPlanError.invalidGraph }
        let known = Set(all), old = Dictionary(uniqueKeysWithValues: zip(ids, keys))
        let statuses = Dictionary(uniqueKeysWithValues: zip(keys, states))
        var dependencies = Dictionary(uniqueKeysWithValues: all.map { ($0, Set<String>()) })
        for edge in edges {
            guard let from = old[try Self.text(edge, 3)], let to = old[try Self.text(edge, 4)],
                  from != to, dependencies[from]?.insert(to).inserted == true
            else { throw StrategyPlanError.invalidGraph }
        }
        for step in change.additions {
            guard Self.validText(step.title, maximum: 240), Self.validText(step.detail, maximum: 4_096),
                  !step.acceptance.isEmpty, step.acceptance.count <= 16,
                  step.acceptance.allSatisfy({ Self.validText($0, maximum: 1_024) }),
                  step.dependsOn.count <= 32
            else { throw StrategyPlanError.invalidGraph }
            for prerequisite in step.dependsOn {
                guard Self.validKey(prerequisite), known.contains(prerequisite), prerequisite != step.key,
                      dependencies[step.key]?.insert(prerequisite).inserted == true
                else { throw StrategyPlanError.invalidGraph }
            }
        }
        for edge in change.prerequisites {
            guard Self.validKey(edge.pendingTask), Self.validKey(edge.newRequirement),
                  statuses[edge.pendingTask] == "pending", added.contains(edge.newRequirement),
                  dependencies[edge.pendingTask]?.insert(edge.newRequirement).inserted == true
            else { throw StrategyPlanError.invalidGraph }
        }
        var ordered: [String] = []
        var resolved = Set<String>()
        while ordered.count < all.count {
            guard let next = all.first(where: { !resolved.contains($0) && dependencies[$0]?.isSubset(of: resolved) == true })
            else { throw StrategyPlanError.invalidGraph }
            ordered.append(next)
            resolved.insert(next)
        }
        return ordered
    }

    /// - Input: native bounded task key.
    /// - Output: true for a nonempty ASCII identifier.
    /// - What: avoid Unicode key aliases and arbitrary graph syntax.
    /// - Dependencies: UTF-8.
    static func validKey(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    /// - Input: reviewed task text and byte bound.
    /// - Output: true for nonempty bounded text without NUL.
    /// - What: only explicit review data, not arbitrary raw source dumps.
    /// - Dependencies: String.
    static func validText(_ value: String, maximum: Int) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= maximum && !value.utf8.contains(0)
    }

    /// - Input: exact old graph, valid typed delta and new revision.
    /// - Output: deterministic clone rows, new IDs and dependency mapping.
    /// - What: preserve old requirements/statuses/criteria, never migrate active links; new work is pending.
    /// - Dependencies: order, existing schema.
    func clone(_ change: StrategyPlanChange, root: String, revisionID: String,
               now: Int64) throws -> (requirements: [Row], nodes: [Row], edges: [Row]) {
        let ordered = try order(change)
        let keyToIndex = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($0.element, Int64($0.offset)) })
        var mapped: [String: String] = [:], keyToID: [String: String] = [:]
        let requirements = self.requirements.map { row -> Row in
            var copy = Array(row.dropFirst())
            copy[0] = UUID().uuidString
            copy[2] = revisionID
            return copy
        }
        var nodes = try self.nodes.map { row -> Row in
            let oldID = try Self.text(row, 1), key = try Self.text(row, 4), id = UUID().uuidString
            mapped[oldID] = id
            keyToID[key] = id
            var copy = Array(row.dropFirst())
            copy[0] = id
            copy[2] = revisionID
            guard let index = keyToIndex[key] else { throw StrategyPlanError.invalidGraph }
            copy[8] = index
            return copy
        }
        for step in change.additions {
            let id = UUID().uuidString
            guard let index = keyToIndex[step.key] else { throw StrategyPlanError.invalidGraph }
            keyToID[step.key] = id
            let acceptance = String(decoding: try JSONEncoder().encode(step.acceptance), as: UTF8.self)
            nodes.append([id, root, revisionID, step.key, step.title, step.detail, "task", "pending", index, acceptance, now, now])
        }
        var edges = try self.edges.map { row -> Row in
            guard let from = mapped[try Self.text(row, 3)], let to = mapped[try Self.text(row, 4)] else {
                throw StrategyPlanError.invalidGraph
            }
            var copy = Array(row.dropFirst())
            copy[0] = UUID().uuidString
            copy[2] = from
            copy[3] = to
            return copy
        }
        let additions = change.additions.flatMap { step in step.dependsOn.map { (step.key, $0) } }
            + change.prerequisites.map { ($0.pendingTask, $0.newRequirement) }
        for (from, to) in additions {
            guard let fromID = keyToID[from], let toID = keyToID[to] else { throw StrategyPlanError.invalidGraph }
            edges.append([UUID().uuidString, root, fromID, toID, "depends_on", now])
        }
        guard edges.count <= 512 else { throw StrategyPlanError.invalidGraph }
        return (requirements, nodes, edges)
    }

    /// - Input: prepared table name, exact field list and validated clone rows.
    /// - Output: one inserted row per input or a transaction-rolling error.
    /// - What: never upsert or nest transactions.
    /// - Dependencies: caller-owned connection and exact SQL placeholders.
    static func insert(_ c: Connection, table: String, columns: String, rows: [Row]) throws {
        let width = columns.split(separator: ",").count
        let placeholders = Array(repeating: "?", count: width).joined(separator: ",")
        for row in rows {
            guard row.count == width else { throw StrategyPlanError.invalidGraph }
            try c.run("INSERT INTO \(table) (\(columns)) VALUES (\(placeholders))", row)
            guard c.changes == 1 else { throw StrategyPlanError.stale }
        }
    }

    /// - Input: expected clone rows and the actual saved graph.
    /// - Output: exact semantic digest excluding new physical row IDs.
    /// - What: read back every promoted field and reject trigger rewriting.
    /// - Dependencies: row ordering, digest.
    static func semantic(_ revision: Row, _ req: [Row], _ nodes: [Row], _ edges: [Row]) throws -> Data {
        /// - Input: clone rows with exact fresh IDs.
        /// - Output: deterministic row ordering.
        /// - What: pair expected and actual fields independently of insertion order.
        /// - Dependencies: ASCII generated IDs.
        func sorted(_ rows: [Row]) -> [Row] {
            rows.sorted { ($0.first as? String ?? "") < ($1.first as? String ?? "") }
        }
        return try digest([[revision], sorted(req), sorted(nodes), sorted(edges)])
    }

    /// - Input: actual new graph after insertion.
    /// - Output: exact semantic value, with no unexpected current links.
    /// - What: clone acceptance does not transfer previous execution sessions.
    /// - Dependencies: semantic.
    func semantic() throws -> Data {
        guard links.isEmpty else { throw StrategyPlanError.invalidGraph }
        return try Self.semantic(Array(revision.dropFirst()), requirements.map { Array($0.dropFirst()) },
            nodes.map { Array($0.dropFirst()) }, edges.map { Array($0.dropFirst()) })
    }
}
