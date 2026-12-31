import Foundation
import SQLite
import MyCoderCore

/// Presentation-safe failure categories. Raw storage errors, SQL, host
/// details and paths are never carried through the passive editor boundary.
package enum ProjectRemoteTargetRegistryFailure: Error, Equatable, Sendable {
    case stale
    case invalidInput
    case unavailable
}

/// A passive editor/read visit captured from the actual registered project.
/// It never carries a verified host pin, tool permission, or model authority.
package struct ProjectRemoteTargetRegistryVisit: Equatable, Sendable {
    fileprivate let manager: ObjectIdentifier
    fileprivate let generation: DatabaseStartupReadReceipt
    fileprivate let owner: ProjectRemoteTargetStore.OwnerWitness
    package var project: ProjectRemoteTarget.Project { owner.project }
}

/// Opaque metadata-only selection from the same SQLite snapshot as the displayed row.
/// It is neither a verified public host key nor permission to connect.
package struct ProjectRemoteTargetRegistrySelection: Sendable {
    fileprivate let manager: ObjectIdentifier
    fileprivate let generation: DatabaseStartupReadReceipt
    fileprivate let stamp: ProjectRemoteTargetRegistryStamp
    fileprivate let project: ProjectRemoteTarget.Project
    fileprivate let createdAt: Int64
}

package struct ProjectRemoteTargetSettingsProject {
    package let record: ProjectRecord
    package let selection: ProjectRemoteTargetRegistrySelection?
}

package struct ManagedProjectRemoteTargetRecord: Equatable, Sendable {
    fileprivate let visit: ProjectRemoteTargetRegistryVisit
    fileprivate let record: ProjectRemoteTargetRecord
    package var target: ProjectRemoteTarget { record.target }

    /// - Input: one exact retained editor visit.
    /// - Output: whether this record originated from the same captured manager/project.
    /// - What: passive row ownership only; never a verification or permission token.
    /// - Dependencies: immutable visit equality.
    package func belongs(to owner: ProjectRemoteTargetRegistryVisit) -> Bool { visit == owner }
}

/// Opaque continuation bound to the exact captured manager/project visit.
package struct ProjectRemoteTargetListCursor: Equatable, Sendable {
    fileprivate let visit: ProjectRemoteTargetRegistryVisit
    fileprivate let afterID: UUID
}

/// A live, bounded snapshot for a passive editor. After edits, restart from
/// the first page; repeated pages do not promise a frozen cross-query catalog.
package struct ProjectRemoteTargetListPage: Equatable, Sendable {
    package let records: [ManagedProjectRemoteTargetRecord]
    package let nextCursor: ProjectRemoteTargetListCursor?
}

extension DatabaseManager {
    /// - Input: original registered project and exact prepared connection generation.
    /// - Output: passive current owner visit, or nil if the registered project is unavailable.
    /// - What: capture once before an explicit editor/read action; never recapture on behalf of a stale caller.
    /// - Dependencies: lifecycle lock, prepared receipt and passive SQLite owner witness.
    package func captureProjectRemoteTargetRegistry(project: ProjectRemoteTarget.Project,
                                                     expectedGeneration: DatabaseStartupReadReceipt) throws
        -> ProjectRemoteTargetRegistryVisit? {
        try withRemoteTargetConnection(expectedGeneration) { db in
            let owner = try ProjectRemoteTargetStore.captureOwner(project: project, on: db)
            return owner.map { .init(manager: ObjectIdentifier(self), generation: expectedGeneration, owner: $0) }
        }
    }

    /// - Input: this window's prepared project registry connection.
    /// - Output: display records plus opaque selections from the same exact SQL snapshot.
    /// - What: retain actual owner identity and creation stamp before the row can become stale.
    /// - Dependencies: lifecycle lock, verified registry owner stamp and existing registry reader.
    package func projectRemoteTargetSettingsProjects() throws -> [ProjectRemoteTargetSettingsProject] {
        guard let generation = startupReadReceipt else { throw ProjectRemoteTargetRegistryFailure.stale }
        return try withRemoteTargetConnection(generation) { db in
            var result: [ProjectRemoteTargetSettingsProject] = []
            try db.transaction(.deferred) {
                let stamp = try ProjectRemoteTargetSchema.verifiedStamp(on: db)
                result = try getAllProjects().map { record in
                    let selection: ProjectRemoteTargetRegistrySelection?
                    if record.archivedAt == nil, record.id.utf8.elementsEqual(record.path.utf8),
                       let stable = record.stableId,
                       let project = ProjectRemoteTarget.Project(stableID: stable, registeredRoot: record.path),
                       let createdAt = Int64(exactly: record.createdAt.timeIntervalSince1970), createdAt > 0 {
                        selection = .init(manager: ObjectIdentifier(self), generation: generation,
                                          stamp: stamp, project: project, createdAt: createdAt)
                    } else {
                        selection = nil
                    }
                    return .init(record: record, selection: selection)
                }
            }
            return result
        }
    }

    /// - Input: immutable selection of the original displayed settings row, not a path lookup.
    /// - Output: exact original passive project visit or stale refusal.
    /// - What: reject replacement/deletion/recreation, including equal-looking rows and full DB reset.
    /// - Dependencies: original prepared generation, registry owner stamp and exact typed SQL owner.
    package func captureProjectRemoteTargetRegistry(selection: ProjectRemoteTargetRegistrySelection) throws
        -> ProjectRemoteTargetRegistryVisit {
        guard selection.manager == ObjectIdentifier(self) else { throw ProjectRemoteTargetRegistryFailure.stale }
        return try withRemoteTargetConnection(selection.generation) { db in
            let owner = try ProjectRemoteTargetStore.captureOwner(project: selection.project,
                expectedStamp: selection.stamp, createdAt: selection.createdAt, on: db)
            return .init(manager: ObjectIdentifier(self), generation: selection.generation, owner: owner)
        }
    }

    /// - Input: explicitly trusted registered root and prepared generation (lower-level read helper, not UI rows).
    /// - Output: original project visit resolved from the actual stored stable ID, or nil.
    /// - What: no stable ID guessed by UI and no recapture against another visible project.
    /// - Dependencies: lifecycle lock, original prepared receipt and one SQLite owner snapshot.
    package func captureProjectRemoteTargetRegistry(registeredRoot: String,
                                                     expectedGeneration: DatabaseStartupReadReceipt) throws
        -> ProjectRemoteTargetRegistryVisit? {
        try withRemoteTargetConnection(expectedGeneration) { db in
            let owner = try ProjectRemoteTargetStore.captureOwner(registeredRoot: registeredRoot, on: db)
            return owner.map { .init(manager: ObjectIdentifier(self), generation: expectedGeneration, owner: $0) }
        }
    }

    /// - Input: exact original owner visit, optional its own cursor, explicit page size from 1 to 100.
    /// - Output: one owner-scoped live page and opaque next cursor, or refusal.
    /// - What: never enumerate a foreign project, decode current passive records without grants.
    /// - Dependencies: lifecycle-protected visit and bounded SQLite keyset page.
    package func listProjectRemoteTargets(visit: ProjectRemoteTargetRegistryVisit,
                                          after cursor: ProjectRemoteTargetListCursor? = nil, limit: Int = 50) throws
        -> ProjectRemoteTargetListPage {
        if let cursor, cursor.visit != visit { throw ProjectRemoteTargetRegistryFailure.stale }
        return try withRemoteTargetVisit(visit) { db in
            let page = try ProjectRemoteTargetStore.list(owner: visit.owner, afterID: cursor?.afterID, limit: limit, on: db)
            let records = page.records.map { ManagedProjectRemoteTargetRecord(visit: visit, record: $0) }
            let next = page.nextID.map { ProjectRemoteTargetListCursor(visit: visit, afterID: $0) }
            return .init(records: records, nextCursor: next)
        }
    }

    /// - Input: exact original registered-project visit and explicitly entered passive metadata.
    /// - Output: new metadata receipt, never a grant.
    /// - What: refuse stale project/reset/manager visits and persist one exact typed record.
    /// - Dependencies: lifecycle-protected original connection and owner-checked SQL transaction.
    package func createProjectRemoteTarget(visit: ProjectRemoteTargetRegistryVisit, endpoint: ProjectRemoteTarget.Endpoint,
                                           remoteRoot: String, hostKeySHA256: Data) throws -> ManagedProjectRemoteTargetRecord {
        try withRemoteTargetVisit(visit) { db in
            let record = try ProjectRemoteTargetStore.create(project: visit.project, endpoint: endpoint,
                remoteRoot: remoteRoot, hostKeySHA256: hostKeySHA256, expectedOwner: visit.owner, on: db)
            return .init(visit: visit, record: record)
        }
    }

    /// - Input: captured project visit and exact target UUID.
    /// - Output: passive matching record or nil for no current target.
    /// - What: refuse stale owner/connection; never search a different project.
    /// - Dependencies: original visit and owner-scoped SQLite read.
    package func readProjectRemoteTarget(id: UUID, visit: ProjectRemoteTargetRegistryVisit) throws
        -> ManagedProjectRemoteTargetRecord? {
        try withRemoteTargetVisit(visit) { db in
            try ProjectRemoteTargetStore.read(id: id, project: visit.project,
                expectedOwner: visit.owner, on: db).map { .init(visit: visit, record: $0) }
        }
    }

    /// - Input: exact previously returned record and replacement metadata.
    /// - Output: same passive UUID at next revision, or explicit stale refusal.
    /// - What: recheck original owner and captured full record, without routing a command.
    /// - Dependencies: retained visit and compare-and-swap transaction.
    package func replaceProjectRemoteTarget(_ expected: ManagedProjectRemoteTargetRecord,
                                            endpoint: ProjectRemoteTarget.Endpoint, remoteRoot: String,
                                            hostKeySHA256: Data) throws -> ManagedProjectRemoteTargetRecord {
        try withRemoteTargetVisit(expected.visit) { db in
            let record = try ProjectRemoteTargetStore.replace(expected.record, endpoint: endpoint,
                remoteRoot: remoteRoot, hostKeySHA256: hostKeySHA256, expectedOwner: expected.visit.owner, on: db)
            return .init(visit: expected.visit, record: record)
        }
    }

    /// - Input: exact previously returned current metadata receipt.
    /// - Output: one revoked/scrubbed identity, or explicit stale refusal.
    /// - What: prevent old editor or copied database receipts from changing a newer record.
    /// - Dependencies: retained visit, exact current owner and revision-CAS transaction.
    package func revokeProjectRemoteTarget(_ expected: ManagedProjectRemoteTargetRecord) throws {
        try withRemoteTargetVisit(expected.visit) { db in
            try ProjectRemoteTargetStore.revoke(expected.record, expectedOwner: expected.visit.owner, on: db)
        }
    }

    /// - Input: original host visit and one synchronous passive storage operation.
    /// - Output: that operation's result only for the same prepared connection.
    /// - What: serialize with normal database reset/reopen and never take a replacement manager as authority.
    /// - Dependencies: manager identity, lifecycle lock, prepared generation and store's owner fence.
    private func withRemoteTargetVisit<T>(_ visit: ProjectRemoteTargetRegistryVisit,
                                          operation: (Connection) throws -> T) throws -> T {
        guard visit.manager == ObjectIdentifier(self) else { throw ProjectRemoteTargetRegistryFailure.stale }
        return try withRemoteTargetConnection(visit.generation, operation: operation)
    }

    /// - Input: exact prepared generation and one synchronous passive metadata operation.
    /// - Output: verified operation result or presentation-safe typed failure.
    /// - What: keep lifecycle fence and redact all raw storage errors at the module boundary.
    /// - Dependencies: lifecycleLock, preparedReceipt and internal storage error mapping.
    private func withRemoteTargetConnection<T>(_ generation: DatabaseStartupReadReceipt,
                                               operation: (Connection) throws -> T) throws -> T {
        do {
            return try lifecycleLock.withLock {
                guard let db, preparedReceipt(for: db) == generation else { throw ProjectRemoteTargetRegistryFailure.stale }
                let result = try operation(db)
                guard preparedReceipt(for: db) == generation else { throw ProjectRemoteTargetRegistryFailure.stale }
                return result
            }
        } catch let failure as ProjectRemoteTargetRegistryFailure {
            throw failure
        } catch let failure as ProjectRemoteTargetStoreError {
            switch failure {
            case .staleRecord: throw ProjectRemoteTargetRegistryFailure.stale
            case .invalidTarget, .invalidPage: throw ProjectRemoteTargetRegistryFailure.invalidInput
            case .invalidSchema, .invalidRecord, .projectUnavailable: throw ProjectRemoteTargetRegistryFailure.unavailable
            }
        } catch {
            throw ProjectRemoteTargetRegistryFailure.unavailable
        }
    }
}
