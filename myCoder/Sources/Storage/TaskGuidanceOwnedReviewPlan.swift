import Foundation
import SQLite
import MyCoderCore

/// Exact, bounded projection of an already prepared project plan. Identity
/// remains local and is not prompt content or an authorization to execute.
package struct TaskGuidanceStoredReviewPlan: Sendable {
    package struct Item: Sendable {
        package let id: String
        package let title: String
        package let status: String
        package let dependsOn: [String]
        package let acceptanceCriteria: [String]
        package let isActive: Bool
    }

    package let items: [Item]
    package let sourceIdentity: [Data]
}

extension DatabaseManager {
    /// - Input: original saved project/chat owner and its exact prepared storage cookie.
    /// - Output: coherent bounded current plan, or denial on missing/unreadable/stale evidence.
    /// - What: read only the retained program connection; never open a project manager or create schema.
    /// - Dependencies: lifecycle lock, SQLite deferred snapshot, exact project namespace and read stamp.
    package func readTaskGuidanceReviewPlan(owner: OrdinaryStoredHistoryOwner,
        expectedStorage: LocalCommandStorageStamp) throws -> TaskGuidanceStoredReviewPlan {
        try Task.checkCancellation()
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: TaskGuidanceStoredReviewPlan?
            var observed: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation)
                        == expectedStorage,
                      let stamp = try PassiveVisualHistorySQL.readStamp(connection) else {
                    throw OrdinaryStoredHistoryReadError.storageChanged
                }
                try ReviewPlanSQL.requireOwner(connection, owner: owner)
                result = try ReviewPlanSQL.read(connection, root: owner.storedDirectory, stamp: stamp)
                observed = stamp
            }
            guard let result, let observed,
                  localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation)
                    == expectedStorage,
                  try PassiveVisualHistorySQL.readStamp(connection) == observed else {
                throw OrdinaryStoredHistoryReadError.storageChanged
            }
            try Task.checkCancellation()
            return result
        }
    }
}


extension DatabaseManager {
    /// - Input: this chat's exact saved project scope and already prepared storage stamp.
    /// - Output: shared current project checklist, distinct from original chat proposal history.
    /// - What: no implicit schema preparation, alias fallback, session-step read or private sibling data.
    /// - Dependencies: one coherent deferred read, exact registry owner and bounded shared graph projection.
    package func readSharedActiveProjectPlan(scope: OrdinaryStoredHistoryScope,
        expectedOwner: ComposerLaunchStorageWitness? = nil) throws -> SharedActiveProjectPlanSnapshot {
        try Task.checkCancellation()
        return try lifecycleLock.withLock {
            guard let c = db else { throw DatabaseError.notInitialized }
            var result: SharedActiveProjectPlanSnapshot?
            var observed: PassiveVisualHistoryReadStamp?
            try c.transaction(.deferred) {
                guard localCommandStorageStamp(on: c, expectedGeneration: scope.storage.generation) == scope.storage,
                      let stamp = try PassiveVisualHistorySQL.readStamp(c) else {
                    throw OrdinaryStoredHistoryReadError.storageChanged
                }
                let root = scope.owner.storedDirectory
                try ReviewPlanSQL.requireOwner(c, owner: scope.owner)
                if let expectedOwner {
                    guard try matchesComposerLaunchStorage(expectedOwner, owner: scope.owner, on: c)
                    else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
                }
                guard scope.owner.storedProjectID.utf8.elementsEqual(root.utf8),
                      try c.scalar("SELECT count(*) FROM main.projects WHERE path=? COLLATE BINARY", root) as? Int64 == 1,
                      try c.scalar("SELECT 1 FROM main.projects WHERE id=? COLLATE BINARY AND path=? COLLATE BINARY AND archived_at IS NULL", root, root) as? Int64 == 1
                else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
                let prefix = ProjectDatabaseManager.resolveNamespacePrefix(projectPath: root)
                if try sharedPlanNamespaceIsAbsent(prefix: prefix, on: c) {
                    result = .init(owner: scope.owner, storage: scope.storage, revisionID: nil,
                        version: nil, items: [], provenance: .noRevision)
                    observed = stamp
                    return
                }
                _ = try strategyPlanPresentationOwner(scope, prefix: prefix, on: c)
                let read = try ReviewPlanSQL.projection(c, root: root, stamp: stamp, requireExactNamespace: true)
                let provenance = sharedProjectPlanProvenance(revisionID: read.revisionID, source: read.source,
                    root: root, prefix: prefix, on: c)
                result = .init(owner: scope.owner, storage: scope.storage, revisionID: read.revisionID,
                    version: read.version, items: read.plan.items, provenance: provenance)
                observed = stamp
            }
            guard let result, let observed,
                  localCommandStorageStamp(on: c, expectedGeneration: scope.storage.generation) == scope.storage,
                  try PassiveVisualHistorySQL.readStamp(c) == observed
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try Task.checkCancellation()
            return result
        }
    }
}

private enum ReviewPlanSQL {
    private struct Namespace {
        let projectID: String
        let revisions: String
        let nodes: String
        let edges: String
    }

    private struct Revision {
        let id: String
        let version: Int64
        let source: String
        let identity: [Data]
    }

    struct Projection {
        let plan: TaskGuidanceStoredReviewPlan
        let revisionID: String?
        let version: Int64?
        let source: String?
    }

    private struct Node {
        let id: String
        let key: String
        let title: String
        let status: String
        let criteria: [String]
        let identity: [Data]
    }

    private struct Edge {
        let from: String
        let to: String
        let kind: String
        let identity: [Data]
    }

    private static let invalid = OrdinaryStoredHistoryReadError.invalidRecord

    /// - Input: original saved chat/project tuple and retained SQLite snapshot.
    /// - Output: only a current active ordinary project owner, or denial.
    /// - What: require exact registry and route bytes; standalone has no project plan.
    /// - Dependencies: existing passive session owner check and BINARY SQL.
    static func requireOwner(_ db: Connection, owner: OrdinaryStoredHistoryOwner) throws {
        let root = owner.storedDirectory
        guard root.hasPrefix("/"), root != "/", PassiveVisualHistorySQL.isDirectory(root),
              PassiveVisualHistorySQL.isIdentifier(owner.sessionID),
              !owner.storedProjectID.isEmpty, PassiveVisualHistorySQL.isDirectory(owner.storedProjectID),
              !owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8) else {
            throw OrdinaryStoredHistoryReadError.invalidOwner
        }
        guard try db.scalar("""
            SELECT 1 FROM main.sessions WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY
              AND directory=? COLLATE BINARY AND typeof(id)='text' AND typeof(project_id)='text'
              AND typeof(directory)='text' AND typeof(is_archived)='integer' AND is_archived=0
              AND parent_session_id IS NULL AND subagent_status IS NULL LIMIT 1
            """, owner.sessionID, owner.storedProjectID, root) as? Int64 == 1,
              try PassiveVisualHistorySQL.ownsSession(db, sessionID: owner.sessionID,
                                                      projectRoot: root, directory: root) else {
            throw OrdinaryStoredHistoryReadError.ownerNotFound
        }
    }

    /// - Input: validated owner and current read stamp.
    /// - Output: exact ordered plan items with full separately retained source identity.
    /// - What: existing latest revision only; no truncation, fallback, file reads or manager creation.
    /// - Dependencies: bounded revision, node and edge projections.
    static func read(_ db: Connection, root: String, stamp: PassiveVisualHistoryReadStamp)
        throws -> TaskGuidanceStoredReviewPlan {
        try projection(db, root: root, stamp: stamp, requireExactNamespace: false).plan
    }

    /// - Input: retained read stamp and whether only the exact namespace is admitted.
    /// - Output: the same complete checklist projection plus its actual latest revision header.
    /// - What: share a single bounded graph reader without altering the guidance identity or alias policy.
    /// - Dependencies: validated revision, nodes and edges.
    static func projection(_ db: Connection, root: String, stamp: PassiveVisualHistoryReadStamp,
                           requireExactNamespace: Bool) throws -> Projection {
        let ns = try namespace(db, root: root, requireExactNamespace: requireExactNamespace)
        var identity = [Data("task-guidance-review-plan@1".utf8), Data(root.utf8),
            Data(ns.projectID.utf8), Data(String(stamp.totalChanges).utf8), Data(String(stamp.dataVersion).utf8)]
        guard let revision = try latest(db, ns: ns) else {
            guard try db.scalar("SELECT 1 FROM main.\(ns.nodes) WHERE project_id=? COLLATE BINARY LIMIT 1",
                       ns.projectID) == nil,
                  try db.scalar("SELECT 1 FROM main.\(ns.edges) WHERE project_id=? COLLATE BINARY LIMIT 1",
                       ns.projectID) == nil else { throw invalid }
            identity.append(Data("no-revision".utf8))
            return .init(plan: .init(items: [], sourceIdentity: identity),
                         revisionID: nil, version: nil, source: nil)
        }
        let nodes = try nodes(db, ns: ns, revision: revision.id)
        let edges = try edges(db, ns: ns, revision: revision.id)
        let byID = Dictionary(uniqueKeysWithValues: nodes.map { (Data($0.id.utf8), Data($0.key.utf8)) })
        var dependencies: [Data: [String]] = [:]
        for edge in edges {
            let from = Data(edge.from.utf8), to = Data(edge.to.utf8)
            guard byID[from] != nil, let key = byID[to],
                  let externalKey = String(data: key, encoding: .utf8) else { throw invalid }
            if edge.kind == "depends_on" { dependencies[from, default: []].append(externalKey) }
        }
        let active = nodes.first(where: { $0.status == "running" }).map { Data($0.id.utf8) }
        let items = nodes.map { node in
            let id = Data(node.id.utf8)
            return TaskGuidanceStoredReviewPlan.Item(id: node.key, title: node.title, status: node.status,
                dependsOn: (dependencies[id] ?? []).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) },
                acceptanceCriteria: node.criteria, isActive: id == active)
        }
        identity += revision.identity
        identity.append(Data(String(nodes.count).utf8))
        identity += nodes.flatMap(\.identity)
        identity.append(Data(String(edges.count).utf8))
        identity += edges.flatMap(\.identity)
        guard identity.reduce(0, { $0 + $1.count }) <= 1_048_576 else { throw invalid }
        return .init(plan: .init(items: items, sourceIdentity: identity),
                     revisionID: revision.id, version: revision.version, source: revision.source)
    }

    /// - Input: exact registered root and current SQLite catalog.
    /// - Output: all three pre-existing tables of the same project namespace.
    /// - What: reuse only the existing authorized one-owner macOS system spelling; never mix namespaces.
    /// - Dependencies: existing pointTable alias rule and exact catalog predicates.
    private static func namespace(_ db: Connection, root: String, requireExactNamespace: Bool) throws -> Namespace {
        let exact = ProjectTableNamespace.tableName(projectID: root, base: "spec_tz_revisions")
        let revisions: String
        if requireExactNamespace {
            revisions = exact
        } else {
            revisions = try DatabaseManager.pointTable(db, root: root, base: "spec_tz_revisions")
        }
        let projectID: String
        if revisions == exact { projectID = root }
        else if !requireExactNamespace, let alternate = DatabaseManager.systemAlias(of: root),
                revisions == ProjectTableNamespace.tableName(projectID: alternate, base: "spec_tz_revisions") {
            projectID = alternate
        } else { throw invalid }
        let nodes = ProjectTableNamespace.tableName(projectID: projectID, base: "spec_nodes")
        let edges = ProjectTableNamespace.tableName(projectID: projectID, base: "spec_edges")
        let count = try db.scalar("""
            SELECT count(*) FROM main.sqlite_master WHERE type='table' AND name COLLATE BINARY IN (?,?,?)
            """, revisions, nodes, edges) as? Int64
        guard count == 3 else { throw invalid }
        return .init(projectID: projectID, revisions: revisions, nodes: nodes, edges: edges)
    }

    /// - Input: existing exact revision table and project identity.
    /// - Output: highest revision's physical identity or proven absence.
    /// - What: do not read the revision markdown/summary or silently accept a tied/malformed latest revision.
    /// - Dependencies: bounded byte projections and explicit ordered SQLite limit.
    private static func latest(_ db: Connection, ns: Namespace) throws -> Revision? {
        let query = try db.prepare("""
            SELECT rowid,version,created_at,\(projection("id", limit: 1024)),
              \(projection("project_id", limit: 4096)),\(projection("source", limit: 1024)),
              \(projection("parent_revision_id", limit: 1024)),parent_revision_id IS NULL
            FROM main.\(ns.revisions) WHERE project_id=? COLLATE BINARY
            ORDER BY version DESC,rowid DESC LIMIT 2
            """, ns.projectID)
        guard let row = try query.failableNext() else { return nil }
        guard row.count == 8, let rowID = row[0] as? Int64, rowID > 0,
              let version = row[1] as? Int64, version > 0, let created = row[2] as? Int64,
              let id = identifier(row[3]), let project = text(row[4]),
              project.utf8.elementsEqual(ns.projectID.utf8), let source = text(row[5]),
              let parentNull = row[7] as? Int64, parentNull == 0 || parentNull == 1 else { throw invalid }
        let parent = identifier(row[6])
        guard (parentNull == 1 && parent == nil) || (parentNull == 0 && parent != nil) else { throw invalid }
        if let next = try query.failableNext(), next.first != nil, next[1] as? Int64 == version { throw invalid }
        return .init(id: id, version: version, source: source,
                     identity: ["revision", String(rowID), String(version), String(created), id, project,
            source, String(parentNull), parent ?? ""].map { Data($0.utf8) })
    }

    /// - Input: existing current revision and node table.
    /// - Output: complete ordered no-more-than-256 node records.
    /// - What: refuse duplicate exact IDs/keys, foreign revision owners and malformed/oversize data, not partial plans.
    /// - Dependencies: SQL limit and strict bounded UTF-8 projections.
    private static func nodes(_ db: Connection, ns: Namespace, revision: String) throws -> [Node] {
        let query = try db.prepare("""
            SELECT rowid,sort_order,created_at,updated_at,\(projection("id", limit: 1024)),
              \(projection("project_id", limit: 4096)),\(projection("revision_id", limit: 1024)),
              \(projection("external_key", limit: 1024)),\(projection("title", limit: 4096)),
              \(projection("kind", limit: 128)),\(projection("status", limit: 128)),
              \(projection("acceptance_criteria", limit: 16384)),acceptance_criteria IS NULL
            FROM main.\(ns.nodes) WHERE revision_id=? COLLATE BINARY
            ORDER BY sort_order,external_key COLLATE BINARY,rowid LIMIT 257
            """, revision)
        var result: [Node] = [], ids = Set<Data>(), keys = Set<Data>()
        var bytes = 0
        while let row = try query.failableNext() {
            try Task.checkCancellation()
            guard result.count < 256 else { throw invalid }
            let node = try node(row, project: ns.projectID, revision: revision)
            guard ids.insert(Data(node.id.utf8)).inserted, keys.insert(Data(node.key.utf8)).inserted else { throw invalid }
            bytes += node.identity.reduce(0) { $0 + $1.count }
            guard bytes <= 1_048_576 else { throw invalid }
            result.append(node)
        }
        return result
    }

    /// - Input: one exact bounded node projection.
    /// - Output: visible fields and separate physical/typed source identity.
    /// - What: preserve raw criteria bytes and complete decoded string order; never map invalid JSON to an empty list.
    /// - Dependencies: strict text, JSONDecoder and exact revision identity.
    private static func node(_ row: [Binding?], project: String, revision: String) throws -> Node {
        guard row.count == 13, let rowID = row[0] as? Int64, rowID > 0,
              let sort = row[1] as? Int64, let created = row[2] as? Int64, let updated = row[3] as? Int64,
              let id = identifier(row[4]), let actualProject = text(row[5]), actualProject.utf8.elementsEqual(project.utf8),
              let actualRevision = identifier(row[6]), actualRevision.utf8.elementsEqual(revision.utf8),
              let key = identifier(row[7]), let title = text(row[8]), let kind = text(row[9]),
              let status = text(row[10]), !status.isEmpty,
              let criteriaNull = row[12] as? Int64, criteriaNull == 0 || criteriaNull == 1 else { throw invalid }
        let raw = text(row[11])
        let criteria: [String]
        if criteriaNull == 1 && raw == nil { criteria = [] }
        else if criteriaNull == 0, let raw {
            criteria = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
            guard criteria.count <= 64, criteria.allSatisfy({ $0.utf8.count <= 2048 && !$0.utf8.contains(0) })
            else { throw invalid }
        } else { throw invalid }
        let identity = ["node", String(rowID), String(sort), String(created), String(updated),
            id, actualProject, actualRevision, key, title, kind, status, String(criteriaNull), raw ?? ""]
            .map { Data($0.utf8) }
        return .init(id: id, key: key, title: title, status: status, criteria: criteria, identity: identity)
    }

    /// - Input: existing edge and node tables, current revision.
    /// - Output: all edges touching current nodes, at most 1024.
    /// - What: include exact source identities and detect cross-revision/foreign dependency corruption rather than omitting it.
    /// - Dependencies: bounded indexed revision membership and strict row decoding.
    private static func edges(_ db: Connection, ns: Namespace, revision: String) throws -> [Edge] {
        let query = try db.prepare("""
            SELECT rowid,created_at,\(projection("id", limit: 1024)),\(projection("project_id", limit: 4096)),
              \(projection("from_node_id", limit: 1024)),\(projection("to_node_id", limit: 1024)),
              \(projection("kind", limit: 128))
            FROM main.\(ns.edges)
            WHERE from_node_id COLLATE BINARY IN (SELECT id FROM main.\(ns.nodes) WHERE revision_id=? COLLATE BINARY)
               OR to_node_id COLLATE BINARY IN (SELECT id FROM main.\(ns.nodes) WHERE revision_id=? COLLATE BINARY)
            ORDER BY created_at,id COLLATE BINARY,rowid LIMIT 1025
            """, revision, revision)
        var result: [Edge] = [], ids = Set<Data>(), bytes = 0
        while let row = try query.failableNext() {
            try Task.checkCancellation()
            guard result.count < 1024, row.count == 7,
                  let rowID = row[0] as? Int64, rowID > 0, let created = row[1] as? Int64,
                  let id = identifier(row[2]), ids.insert(Data(id.utf8)).inserted,
                  let project = text(row[3]), project.utf8.elementsEqual(ns.projectID.utf8),
                  let from = identifier(row[4]), let to = identifier(row[5]), let kind = text(row[6])
            else { throw invalid }
            let identity = ["edge", String(rowID), String(created), id, project, from, to, kind].map { Data($0.utf8) }
            bytes += identity.reduce(0) { $0 + $1.count }
            guard bytes <= 1_048_576 else { throw invalid }
            result.append(.init(from: from, to: to, kind: kind, identity: identity))
        }
        return result
    }

    /// - Input: compile-time SQL column spelling and explicit byte ceiling.
    /// - Output: projection that never materializes oversized or non-text column data.
    /// - What: required null checks are performed after selection, not filtered from history.
    /// - Dependencies: SQLite CASE, typeof, CAST and length.
    private static func projection(_ column: String, limit: Int) -> String {
        "CASE WHEN typeof(\(column))='text' AND length(CAST(\(column) AS BLOB))<=\(limit) THEN CAST(\(column) AS BLOB) END"
    }

    /// - Input: SQLite BLOB projection.
    /// - Output: exact UTF-8 text without embedded NUL, or nil.
    /// - What: never coerce malformed/oversized data to valid plan input.
    /// - Dependencies: strictPointTaskText.
    private static func text(_ raw: Binding?) -> String? {
        guard let value = DatabaseManager.strictPointTaskText(raw), !value.utf8.contains(0) else { return nil }
        return value
    }

    /// - Input: SQLite bounded identifier projection.
    /// - Output: exact nonempty UTF-8 identity.
    /// - What: no canonical character equality or path normalization.
    /// - Dependencies: strict text and passive identifier validation.
    private static func identifier(_ raw: Binding?) -> String? {
        guard let value = text(raw), PassiveVisualHistorySQL.isIdentifier(value) else { return nil }
        return value
    }
}
