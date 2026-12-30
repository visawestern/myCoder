import Foundation
import SQLite

/// Denial-only witness for the exact registered project and saved session
/// before the same-discovery routed instruction is assembled.
package struct CapturedRoutedProjectRegistryWitness: Equatable, Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    fileprivate let manager: ObjectIdentifier
    fileprivate let projectRowID: Int64
    fileprivate let sessionRowID: Int64
    fileprivate let stableID: Data
}

extension DatabaseManager {
    /// - Input: exact saved predecessor and its storage stamp.
    /// - Output: one non-archived registered-project receipt or nil.
    /// - What: capture original registry identity before discovery, not a later visible working directory.
    /// - Dependencies: prepared SQLite snapshot and binary owner/session/project keys.
    package func captureRoutedProjectRegistry(_ scope: OrdinaryStoredHistoryScope) throws
        -> CapturedRoutedProjectRegistryWitness? {
        let owner = scope.owner
        let root = owner.storedDirectory
        guard root.hasPrefix("/"), root != "/", !root.utf8.contains(0),
              root.utf8.count <= 4_096, owner.storedProjectID.utf8.elementsEqual(root.utf8),
              let db, localCommandStorageStamp(on: db, expectedGeneration: scope.storage.generation)
                  == scope.storage else { return nil }
        var witness: CapturedRoutedProjectRegistryWitness?
        try db.transaction(.deferred) {
            guard localCommandStorageStamp(on: db, expectedGeneration: scope.storage.generation) == scope.storage,
                  try PassiveVisualHistorySQL.ownsSession(db, sessionID: owner.sessionID, projectRoot: root, directory: root)
            else { return }
            let rows = try SQLiteSafeQuery.rows(db.prepare("""
                SELECT p.rowid,s.rowid,CAST(p.stable_id AS BLOB)
                FROM main.sessions s JOIN main.projects p ON p.id=s.project_id COLLATE BINARY
                WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY
                  AND s.directory=? COLLATE BINARY AND p.path=? COLLATE BINARY
                  AND s.is_archived=0 AND p.archived_at IS NULL
                  AND typeof(s.id)='text' AND typeof(s.project_id)='text'
                  AND typeof(s.directory)='text' AND typeof(p.id)='text' AND typeof(p.path)='text'
                  AND typeof(p.stable_id)='text' AND length(CAST(p.stable_id AS BLOB)) BETWEEN 1 AND 1024
                LIMIT 2
                """, owner.sessionID, owner.storedProjectID, root, root))
            guard rows.count == 1, let row = rows.first, row.count == 3,
                  let project = row[0] as? Int64, project > 0, let session = row[1] as? Int64, session > 0,
                  let bytes = row[2] as? Blob, String(bytes: bytes.bytes, encoding: .utf8) != nil,
                  !bytes.bytes.contains(0) else { return }
            witness = .init(owner: owner, storage: scope.storage, manager: ObjectIdentifier(self),
                projectRowID: project, sessionRowID: session, stableID: Data(bytes.bytes))
        }
        guard localCommandStorageStamp(on: db, expectedGeneration: scope.storage.generation)
                == scope.storage else { return nil }
        return witness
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
