import Foundation
import SQLite
import MyCoderCore

/// Inert exact metadata receipt, not evidence of host-pin verification or
/// permission to dispatch. No model/terminal/provider input is accepted here.
struct ProjectRemoteTargetRecord: Equatable, Sendable {
    let target: ProjectRemoteTarget
    fileprivate let epoch: UUID
    // Ephemeral physical row witness; not persisted target identity. A new
    // editor captured after VACUUM may still read the same persistent target.
    fileprivate let projectRowID: Int64
    fileprivate let projectCreatedAt: Int64
}

/// Passive SQL component. The host adapter must acquire the actual
/// DatabaseManager lifecycle and original owner fence before calling it.
/// It is not exposed as a model tool or an authorization source.
enum ProjectRemoteTargetStore {
    struct OwnerWitness: Equatable, Sendable {
        let project: ProjectRemoteTarget.Project
        fileprivate let stamp: ProjectRemoteTargetRegistryStamp
        fileprivate let rowID: Int64
        fileprivate let createdAt: Int64
    }

    struct Page {
        let records: [ProjectRemoteTargetRecord]
        let nextID: UUID?
    }

    static let listSQL = """
        SELECT id,revision,host,login,port,remote_root,host_key_sha256 FROM main.project_remote_target
        WHERE state='recorded' AND project_stable_id=? AND project_root=? AND project_created_at=?
          AND id>? COLLATE BINARY ORDER BY id COLLATE BINARY LIMIT ?
        """

    private struct OwnerRow: Equatable {
        let rowID: Int64
        let createdAt: Int64
    }

    /// - Input: original selected registered project and caller-owned connection.
    /// - Output: exact captured project/registry witness or nil.
    /// - What: bind to monotone project-owner changes, not just a reusable rowid/created timestamp.
    /// - Dependencies: verified schema, deferred transaction, exact owner lookup.
    static func captureOwner(project: ProjectRemoteTarget.Project, on db: Connection) throws -> OwnerWitness? {
        var result: OwnerWitness?
        try db.transaction(.deferred) {
            let current = try ownerContext(project, expected: nil, on: db)
            if let owner = current.owner { result = witness(project, stamp: current.stamp, owner: owner) }
        }
        return result
    }

    /// - Input: original displayed settings snapshot's typed owner and creation/stamp evidence.
    /// - Output: exact owner visit or stale refusal.
    /// - What: resolve only the retained project under its original registry incarnation and revision.
    /// - Dependencies: verified passive registry stamp and byte-exact owner row.
    static func captureOwner(project: ProjectRemoteTarget.Project, expectedStamp: ProjectRemoteTargetRegistryStamp,
                             createdAt: Int64, on db: Connection) throws -> OwnerWitness {
        var result: OwnerWitness?
        try db.transaction(.deferred) {
            let current = try ownerContext(project, expected: nil, on: db)
            guard current.stamp == expectedStamp, let owner = current.owner, owner.createdAt == createdAt
            else { throw ProjectRemoteTargetStoreError.staleRecord }
            result = witness(project, stamp: current.stamp, owner: owner)
        }
        guard let result else { throw ProjectRemoteTargetStoreError.staleRecord }
        return result
    }

    /// - Input: byte-exact registered root from an already trusted caller (not a delayed display row).
    /// - Output: typed project owner captured using the actual stored stable ID, or nil.
    /// - What: resolve and verify one owner inside the same deferred snapshot, never infer identity from the path.
    /// - Dependencies: bounded binary registry lookup, explicit Core validation and owner witness.
    static func captureOwner(registeredRoot: String, on db: Connection) throws -> OwnerWitness? {
        let root = Data(registeredRoot.utf8)
        guard (2...4_096).contains(root.count), root.first == 47, !root.contains(0) else { return nil }
        var result: OwnerWitness?
        try db.transaction(.deferred) {
            let rows = try SQLiteSafeQuery.rows(db.prepare("""
                SELECT typeof(stable_id),CAST(stable_id AS BLOB) FROM main.projects
                WHERE CAST(id AS BLOB)=? OR CAST(path AS BLOB)=? LIMIT 2
                """, blob(root), blob(root)))
            guard rows.count == 1, let row = rows.first, row.count == 2, row[0] as? String == "text",
                  let stored = row[1] as? Blob, let stable = String(data: Data(stored.bytes), encoding: .utf8),
                  Data(stable.utf8) == Data(stored.bytes),
                  let project = ProjectRemoteTarget.Project(stableID: stable, registeredRoot: registeredRoot)
            else { return }
            let current = try ownerContext(project, expected: nil, on: db)
            if let owner = current.owner { result = witness(project, stamp: current.stamp, owner: owner) }
        }
        return result
    }

    /// - Input: a registered project and explicitly entered target metadata on a caller-owned connection.
    /// - Output: a new passive UUID receipt.
    /// - What: allocate an identity, then persist under current exact project ownership; no grant is emitted.
    /// - Dependencies: verified schema, immediate transaction, exact owner lookup and typed Core validation.
    static func create(project: ProjectRemoteTarget.Project, endpoint: ProjectRemoteTarget.Endpoint,
                       remoteRoot: String, hostKeySHA256: Data, expectedOwner: OwnerWitness? = nil,
                       on db: Connection) throws -> ProjectRemoteTargetRecord {
        guard let target = ProjectRemoteTarget(id: UUID(), revision: 1, project: project,
            endpoint: endpoint, remoteRoot: remoteRoot, hostKeySHA256: hostKeySHA256)
        else { throw ProjectRemoteTargetStoreError.invalidTarget }
        var result: ProjectRemoteTargetRecord?
        try db.transaction(.immediate) {
            let current = try ownerContext(project, expected: expectedOwner, on: db)
            guard let owner = current.owner else { throw ProjectRemoteTargetStoreError.projectUnavailable }
            let epoch = current.stamp.epoch
            let expected = record(target, epoch: epoch, owner: owner)
            try db.run("""
                INSERT INTO main.project_remote_target(id,revision,state,project_created_at,project_stable_id,
                  project_root,host,login,port,remote_root,host_key_sha256)
                VALUES(?,1,'recorded',?,?,?,?,?,?,?,?)
                """, target.id.uuidString, owner.createdAt, blob(project.stableID),
                blob(project.registeredRoot), endpoint.host, endpoint.login, Int64(endpoint.port),
                blob(target.remoteRoot), blob(target.hostKeySHA256))
            guard db.changes == 1, try readCurrent(target.id, project: project, epoch: epoch, on: db) == expected
            else { throw ProjectRemoteTargetStoreError.invalidRecord }
            result = expected
        }
        guard let result else { throw ProjectRemoteTargetStoreError.invalidRecord }
        return result
    }

    /// - Input: exact registered project and a target UUID.
    /// - Output: one current passive record or nil; schema/storage errors throw.
    /// - What: read a coherent owner-scoped snapshot without creating schema or trusting Git remotes.
    /// - Dependencies: deferred transaction, schema and exact owner lookup.
    static func read(id: UUID, project: ProjectRemoteTarget.Project, expectedOwner: OwnerWitness? = nil,
                     on db: Connection) throws
        -> ProjectRemoteTargetRecord? {
        var result: ProjectRemoteTargetRecord?
        try db.transaction(.deferred) {
            let current = try ownerContext(project, expected: expectedOwner, on: db)
            result = try readCurrent(id, project: project, epoch: current.stamp.epoch, on: db)
        }
        return result
    }

    /// - Input: original exact owner witness, optional previous immutable UUID and bounded page size.
    /// - Output: one live metadata page, including a next ID only when another row exists.
    /// - What: keyset page on the owner index; decode every returned row, never silently skip corrupt metadata.
    /// - Dependencies: deferred owner snapshot, binary immutable ID order and typed decoder.
    static func list(owner expectedOwner: OwnerWitness, afterID: UUID?, limit: Int, on db: Connection) throws -> Page {
        guard (1...100).contains(limit) else { throw ProjectRemoteTargetStoreError.invalidPage }
        var result: Page?
        try db.transaction(.deferred) {
            let project = expectedOwner.project
            let current = try ownerContext(project, expected: expectedOwner, on: db)
            guard let owner = current.owner else { throw ProjectRemoteTargetStoreError.staleRecord }
            let rows = try SQLiteSafeQuery.rows(db.prepare(listSQL, blob(project.stableID),
                blob(project.registeredRoot), owner.createdAt, afterID?.uuidString ?? "", Int64(limit + 1)))
            let decoded = try rows.map { row -> ProjectRemoteTargetRecord in
                guard row.count == 7, let spelling = row[0] as? String,
                      let id = UUID(uuidString: spelling), spelling.utf8.elementsEqual(id.uuidString.utf8)
                else { throw ProjectRemoteTargetStoreError.invalidRecord }
                return try decodeRecord(Array(row.dropFirst()), id: id, project: project,
                                        epoch: current.stamp.epoch, owner: owner)
            }
            let records = Array(decoded.prefix(limit))
            result = .init(records: records, nextID: decoded.count > limit ? records.last?.target.id : nil)
        }
        guard let result else { throw ProjectRemoteTargetStoreError.invalidRecord }
        return result
    }

    /// - Input: exact previously read receipt and newly entered passive target fields.
    /// - Output: same UUID at the next revision or explicit stale refusal.
    /// - What: compare-and-swap full current receipt, never write a revoked or foreign record.
    /// - Dependencies: verified schema, immediate transaction, typed target validation.
    static func replace(_ expected: ProjectRemoteTargetRecord, endpoint: ProjectRemoteTarget.Endpoint,
                        remoteRoot: String, hostKeySHA256: Data, expectedOwner: OwnerWitness? = nil,
                        on db: Connection) throws
        -> ProjectRemoteTargetRecord {
        let previous = expected.target
        guard previous.revision < UInt64(Int64.max),
              let next = ProjectRemoteTarget(id: previous.id, revision: previous.revision + 1, project: previous.project,
                  endpoint: endpoint, remoteRoot: remoteRoot, hostKeySHA256: hostKeySHA256)
        else { throw ProjectRemoteTargetStoreError.invalidTarget }
        var result: ProjectRemoteTargetRecord?
        try db.transaction(.immediate) {
            let epoch = try requireCurrent(expected, owner: expectedOwner, on: db)
            let updated = ProjectRemoteTargetRecord(target: next, epoch: epoch,
                projectRowID: expected.projectRowID, projectCreatedAt: expected.projectCreatedAt)
            try db.run("""
                UPDATE main.project_remote_target SET revision=?,host=?,login=?,port=?,remote_root=?,host_key_sha256=?
                WHERE id=? COLLATE BINARY AND state='recorded' AND revision=?
                """, Int64(next.revision), endpoint.host, endpoint.login, Int64(endpoint.port),
                blob(next.remoteRoot), blob(next.hostKeySHA256), previous.id.uuidString, Int64(previous.revision))
            guard db.changes == 1, try readCurrent(next.id, project: next.project, epoch: epoch, on: db) == updated
            else { throw ProjectRemoteTargetStoreError.staleRecord }
            result = updated
        }
        guard let result else { throw ProjectRemoteTargetStoreError.staleRecord }
        return result
    }

    /// - Input: an exact current passive receipt.
    /// - Output: scrubbed, terminal UUID tombstone or stale refusal.
    /// - What: invalidate one record without reusing its ID or retaining its destination.
    /// - Dependencies: verified schema, immediate transaction and exact expected revision.
    static func revoke(_ expected: ProjectRemoteTargetRecord, expectedOwner: OwnerWitness? = nil,
                       on db: Connection) throws {
        try db.transaction(.immediate) {
            _ = try requireCurrent(expected, owner: expectedOwner, on: db)
            try db.run("""
                UPDATE main.project_remote_target SET \(ProjectRemoteTargetSchema.revokeAssignment)
                WHERE id=? COLLATE BINARY AND state='recorded' AND revision=?
                """, expected.target.id.uuidString, Int64(expected.target.revision))
            guard db.changes == 1 else { throw ProjectRemoteTargetStoreError.staleRecord }
        }
    }

    /// - Input: original exact receipt and a retained write transaction.
    /// - Output: same schema epoch if every current fact still matches.
    /// - What: reject ABA schema reset, changed owner, revision or full target fields.
    /// - Dependencies: schema verification and binary owner-scoped current read.
    private static func requireCurrent(_ expected: ProjectRemoteTargetRecord, owner: OwnerWitness?,
                                       on db: Connection) throws -> UUID {
        let current = try ownerContext(expected.target.project, expected: owner, on: db)
        let epoch = current.stamp.epoch
        guard epoch == expected.epoch,
              try readCurrent(expected.target.id, project: expected.target.project, epoch: epoch, on: db) == expected
        else { throw ProjectRemoteTargetStoreError.staleRecord }
        return epoch
    }

    /// - Input: exact project and optional original captured owner, in current transaction.
    /// - Output: verified schema stamp plus current owner, or stale-visit refusal.
    /// - What: deny changed identity even if all apparent project row fields were recreated.
    /// - Dependencies: monotone owner revision and exact owner row.
    private static func ownerContext(_ project: ProjectRemoteTarget.Project, expected: OwnerWitness?, on db: Connection)
        throws -> (stamp: ProjectRemoteTargetRegistryStamp, owner: OwnerRow?) {
        let stamp = try ProjectRemoteTargetSchema.verifiedStamp(on: db)
        let owner = try ownerRow(project, on: db)
        if let expected {
            guard let owner, witness(project, stamp: stamp, owner: owner) == expected
            else { throw ProjectRemoteTargetStoreError.staleRecord }
        }
        return (stamp, owner)
    }

    /// - Input: original project, verified epoch/revision, and physical owner row.
    /// - Output: immutable exact ownership receipt, never permission.
    /// - What: bind byte-exact logical owner and non-reused schema/owner revision.
    /// - Dependencies: value construction.
    private static func witness(_ project: ProjectRemoteTarget.Project, stamp: ProjectRemoteTargetRegistryStamp,
                                owner: OwnerRow) -> OwnerWitness {
        .init(project: project, stamp: stamp, rowID: owner.rowID, createdAt: owner.createdAt)
    }

    /// - Input: selected project's raw stable identifier and root.
    /// - Output: exactly one registered, non-archived physical owner or nil.
    /// - What: refuse ambiguous stable ID, invalid row shape and path/ID aliases; never normalize.
    /// - Dependencies: fixed project schema, bound BLOB and binary equality.
    private static func ownerRow(_ project: ProjectRemoteTarget.Project, on db: Connection) throws -> OwnerRow? {
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT rowid,created_at,typeof(stable_id),typeof(id),typeof(path),
              CAST(id AS BLOB),CAST(path AS BLOB),CAST(stable_id AS BLOB),archived_at
            FROM main.projects WHERE CAST(stable_id AS BLOB)=?
              OR CAST(id AS BLOB)=? OR CAST(path AS BLOB)=? LIMIT 2
            """, blob(project.stableID), blob(project.registeredRoot), blob(project.registeredRoot)))
        guard rows.count == 1, let row = rows.first, row.count == 9,
              let rowID = row[0] as? Int64, rowID > 0, let createdAt = row[1] as? Int64, createdAt > 0,
              row[2] as? String == "text", row[3] as? String == "text", row[4] as? String == "text",
              let id = row[5] as? Blob, let path = row[6] as? Blob, let stable = row[7] as? Blob, row[8] == nil,
              Data(id.bytes) == project.registeredRoot, Data(path.bytes) == project.registeredRoot,
              Data(stable.bytes) == project.stableID
        else { return nil }
        return .init(rowID: rowID, createdAt: createdAt)
    }

    /// - Input: one exact project/target identity and existing transaction.
    /// - Output: a current record for this owner or nil; corrupt owned records throw.
    /// - What: query only live exact owner row, retain destination bytes without normalization.
    /// - Dependencies: owner row, typed decoder and bound SQL.
    private static func readCurrent(_ id: UUID, project: ProjectRemoteTarget.Project, epoch: UUID,
                                    on db: Connection) throws -> ProjectRemoteTargetRecord? {
        guard let owner = try ownerRow(project, on: db) else { return nil }
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT revision,host,login,port,remote_root,host_key_sha256 FROM main.project_remote_target
            WHERE id=? COLLATE BINARY AND state='recorded' AND project_created_at=?
              AND project_stable_id=? AND project_root=? LIMIT 2
            """, id.uuidString, owner.createdAt, blob(project.stableID), blob(project.registeredRoot)))
        guard !rows.isEmpty else { return nil }
        guard rows.count == 1, let row = rows.first else { throw ProjectRemoteTargetStoreError.invalidRecord }
        return try decodeRecord(row, id: id, project: project, epoch: epoch, owner: owner)
    }

    /// - Input: one exact owner-scoped row, its UUID and actual owner snapshot.
    /// - Output: typed passive record or explicit data-shape failure.
    /// - What: identical strict field validation for single-row and bounded page reads.
    /// - Dependencies: Core target validator, raw UTF-8/digest bytes.
    private static func decodeRecord(_ row: [Binding?], id: UUID, project: ProjectRemoteTarget.Project,
                                     epoch: UUID, owner: OwnerRow) throws -> ProjectRemoteTargetRecord {
        guard row.count == 6,
              let revision = row[0] as? Int64, revision > 0, let host = row[1] as? String,
              let login = row[2] as? String, let port = row[3] as? Int64, (1...65_535).contains(port),
              let remote = row[4] as? Blob, let root = String(data: Data(remote.bytes), encoding: .utf8),
              let pin = row[5] as? Blob, let endpoint = ProjectRemoteTarget.Endpoint(host: host, login: login, port: Int(port)),
              let target = ProjectRemoteTarget(id: id, revision: UInt64(revision), project: project,
                  endpoint: endpoint, remoteRoot: root, hostKeySHA256: Data(pin.bytes)),
              target.remoteRoot == Data(remote.bytes)
        else { throw ProjectRemoteTargetStoreError.invalidRecord }
        return record(target, epoch: epoch, owner: owner)
    }

    /// - Input: verified target, schema epoch and actual captured owner row.
    /// - Output: passive immutable receipt.
    /// - What: keep exact physical row/creation evidence for subsequent CAS.
    /// - Dependencies: value construction.
    private static func record(_ target: ProjectRemoteTarget, epoch: UUID, owner: OwnerRow) -> ProjectRemoteTargetRecord {
        .init(target: target, epoch: epoch, projectRowID: owner.rowID, projectCreatedAt: owner.createdAt)
    }

    /// - Input: existing exact bytes.
    /// - Output: SQLite BLOB binding.
    /// - What: preserve UTF-8 identity without Swift Unicode equality or text collation.
    /// - Dependencies: SQLite.Blob.
    private static func blob(_ data: Data) -> Blob {
        .init(bytes: Array(data))
    }
}
