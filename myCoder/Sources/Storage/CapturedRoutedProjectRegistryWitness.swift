import Foundation
import SQLite

/// Denial-only witness for the exact registered project and saved session
/// before the same-discovery routed instruction is assembled.
package struct CapturedRoutedProjectRegistryWitness: Equatable, Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    fileprivate let manager: ObjectIdentifier
    fileprivate let sessionIncarnation: Int64
    fileprivate let projectCreatedAt: Int64
    fileprivate let stableID: Data
}

extension DatabaseManager {
    /// - Input: exact saved predecessor and its storage stamp.
    /// - Output: one non-archived registered-project receipt or nil.
    /// - What: capture original registry identity before discovery, not a later visible working directory.
    /// - Dependencies: prepared SQLite snapshot and binary owner/session/project keys.
    package func captureRoutedProjectRegistry(_ scope: OrdinaryStoredHistoryScope) throws
        -> CapturedRoutedProjectRegistryWitness? {
        try lifecycleLock.withLock {
            guard let connection = db, localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation)
                      == scope.storage else { return nil }
            var result: CapturedRoutedProjectRegistryWitness?
            try connection.transaction(.deferred) {
                result = try routedRegistryWitness(scope, on: connection)
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation)
                    == scope.storage else { return nil }
            return result
        }
    }

    /// - Input: exact owner and caller's retained transaction connection.
    /// - Output: the same registered-parent receipt or nil, without starting a nested transaction.
    /// - What: use the actual SQLite project/session rows and any persisted route on this connection.
    /// - Dependencies: current storage, binary route and stable project incarnation.
    private func routedRegistryWitness(_ scope: OrdinaryStoredHistoryScope, on connection: Connection) throws
        -> CapturedRoutedProjectRegistryWitness? {
        let owner = scope.owner, root = owner.storedDirectory
        guard root.hasPrefix("/"), root != "/", !root.utf8.contains(0),
              root.utf8.count <= 4_096, owner.storedProjectID.utf8.elementsEqual(root.utf8),
              localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage,
              try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID, projectRoot: root, directory: root)
        else { return nil }
        try RoutedSessionIncarnationSchema.verifyMetadata(on: connection)
        let rows = try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT i.incarnation,p.created_at,CAST(p.stable_id AS BLOB)
            FROM main.sessions s JOIN main.projects p ON p.id=s.project_id COLLATE BINARY
            JOIN main.routed_session_incarnation i ON i.session_id=CAST(s.id AS BLOB)
            WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY
              AND s.directory=? COLLATE BINARY AND p.path=? COLLATE BINARY
              AND typeof(s.is_archived)='integer' AND s.is_archived=0 AND p.archived_at IS NULL
              AND s.parent_session_id IS NULL AND s.subagent_status IS NULL
              AND typeof(s.id)='text' AND typeof(s.project_id)='text'
              AND typeof(s.directory)='text' AND typeof(p.id)='text' AND typeof(p.path)='text'
              AND typeof(p.stable_id)='text' AND length(CAST(p.stable_id AS BLOB)) BETWEEN 1 AND 1024
            LIMIT 2
            """, owner.sessionID, owner.storedProjectID, root, root))
        guard rows.count == 1, let row = rows.first, row.count == 3,
              let session = row[0] as? Int64, session > 0, let projectCreation = row[1] as? Int64,
              let bytes = row[2] as? Blob, String(bytes: bytes.bytes, encoding: .utf8) != nil,
              !bytes.bytes.contains(0) else { return nil }
        return .init(owner: owner, storage: scope.storage, manager: ObjectIdentifier(self),
            sessionIncarnation: session, projectCreatedAt: projectCreation, stableID: Data(bytes.bytes))
    }

    /// - Input: original registry and the already-open caller transaction.
    /// - Output: exact parent/route/stamp match on this physical connection.
    /// - What: storage DML callers revalidate inside their immediate transaction, with no nested transaction or connection recapture.
    /// - Dependencies: same captured registered owner and registry query.
    func matchesRoutedRegistry(_ witness: CapturedRoutedProjectRegistryWitness, on connection: Connection) throws -> Bool {
        guard witness.manager == ObjectIdentifier(self) else { return false }
        return try routedRegistryWitness(.init(owner: witness.owner, storage: witness.storage), on: connection) == witness
    }

    /// - Input: previously captured exact registered project and saved session.
    /// - Output: true only when it is still the same physical registry owner.
    /// - What: detects changed path, session ownership, project incarnation and storage replacement.
    /// - Dependencies: the same manager and a fresh bounded read-only receipt.
    package func isRoutedProjectRegistryCurrent(_ witness: CapturedRoutedProjectRegistryWitness) throws -> Bool {
        guard witness.manager == ObjectIdentifier(self) else { return false }
        return try captureRoutedProjectRegistry(.init(owner: witness.owner, storage: witness.storage)) == witness
    }
}
