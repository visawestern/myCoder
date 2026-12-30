import Foundation
import SQLite
import Synchronization
import MyCoderCore

/// A successful preflight is only valid on the same prepared generation and
/// global schema cookie. Bound memory to the most recent exact project roots.
private enum DirectNamespaceReadiness {
    struct Key: Hashable, Sendable {
        let generation: UUID
        let schemaVersion: Int64
        let root: Data
    }

    static let prepared = Mutex<Set<Key>>([])

    /// - Input: a verified complete namespace stamp after the transaction commits.
    /// - Output: no value; the warm preflight may reuse this exact stamp.
    /// - What: bounded memory only, never trust a different connection generation/schema/root.
    /// - Dependencies: Mutex and immutable readiness key.
    static func remember(_ key: Key) {
        prepared.withLock { keys in
            if keys.count >= 128 { keys.removeAll() }
            _ = keys.insert(key)
        }
    }
}

extension DatabaseManager {
    /// - Input: exact settled saved direct project owner before any authored append/phase capture.
    /// - Output: same owner and coherent post-provision schema cookie.
    /// - What: prepare the namespace later needed by snapshot/undo/tools on this program DB only;
    ///   warm requests with the same stamp perform no schema or content writes.
    /// - Dependencies: lifecycle ownership, active exact saved route, ProjectDatabaseManager schema/identity.
    package func prepareDirectProjectNamespace(before initial: OrdinaryStoredHistoryScope)
        throws -> OrdinaryStoredHistoryScope {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try requireActiveDirectNamespace(initial, on: connection)
            let root = initial.owner.storedDirectory
            let initialKey = directNamespaceKey(initial)
            if DirectNamespaceReadiness.prepared.withLock({ $0.contains(initialKey) }) { return initial }
            var prepared: OrdinaryStoredHistoryScope?
            try connection.transaction(.immediate) {
                try requireActiveDirectNamespace(initial, on: connection)
                let url = URL(fileURLWithPath: isInMemory ? "/dev/null" : dbPath)
                try ProjectDatabaseManager.prepareOwnedDirectNamespace(projectPath: root, on: connection,
                    databaseFileURL: url)
                guard let storage = localCommandStorageStamp(on: connection, expectedGeneration: initial.storage.generation)
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                prepared = .init(owner: initial.owner, storage: storage)
            }
            guard let prepared else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try requireActiveDirectNamespace(prepared, on: connection)
            DirectNamespaceReadiness.remember(directNamespaceKey(prepared))
            return prepared
        }
    }

    /// - Input: one saved scope with the current SQLite generation and schema cookie.
    /// - Output: bounded cache key for the namespace, not a permission or stored human identity.
    /// - What: never reuse a readiness stamp across a database reset or schema change.
    /// - Dependencies: exact UTF-8 registered root and existing prepared generation.
    private func directNamespaceKey(_ scope: OrdinaryStoredHistoryScope) -> DirectNamespaceReadiness.Key {
        .init(generation: scope.storage.generation.guidanceVisitIdentity, schemaVersion: scope.storage.schemaVersion,
              root: Data(scope.owner.storedDirectory.utf8))
    }

    /// - Input: exact prepared scope and connection held by the caller.
    /// - Output: no value or denial, before any project namespace DDL.
    /// - What: require a live active registered project and its exact canonical root/session/route,
    ///   never create a namespace for standalone, foreign, archived or managed/subagent chats.
    /// - Dependencies: Storage's owner/route query and exact directory used by ProjectDatabaseManager.
    private func requireActiveDirectNamespace(_ scope: OrdinaryStoredHistoryScope, on connection: Connection) throws {
        let owner = scope.owner
        let root = owner.storedDirectory
        var directory: ObjCBool = false
        guard !Task.isCancelled, root.hasPrefix("/"), root != "/", !root.utf8.contains(0),
              !owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8),
              root.utf8.elementsEqual(ChatSession.normalizedPath(root).utf8),
              FileManager.default.fileExists(atPath: root, isDirectory: &directory), directory.boolValue
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
        else { throw OrdinaryStoredHistoryReadError.storageChanged }
        guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID,
                  projectRoot: root, directory: root),
              try connection.scalar("SELECT 1 FROM main.sessions s JOIN main.projects p ON p.id=s.project_id COLLATE BINARY "
                + "WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY "
                + "AND p.path=? COLLATE BINARY AND p.archived_at IS NULL AND typeof(s.is_archived)='integer' "
                + "AND s.is_archived=0 AND s.parent_session_id IS NULL AND s.subagent_status IS NULL "
                + "AND NOT EXISTS (SELECT 1 FROM main.projects other WHERE other.path=p.path COLLATE BINARY "
                + "AND other.id!=p.id COLLATE BINARY) LIMIT 1", owner.sessionID, owner.storedProjectID, root, root) as? Int64 == 1
        else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
        guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
        else { throw OrdinaryStoredHistoryReadError.storageChanged }
    }
}
