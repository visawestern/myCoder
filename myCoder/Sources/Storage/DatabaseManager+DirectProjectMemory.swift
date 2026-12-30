import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: a settled saved-project scope before the outgoing request captures its final schema cookie.
    /// - Output: the identical owner and its post-provision cookie, or an explicit refusal.
    /// - What: initialize only the exact project's memory table on the current program database; warm reads do not write.
    /// - Dependencies: prepared connection, exact persisted session/project/route, ProjectMemoryStore.
    package func prepareDirectProjectMemory(before scope: OrdinaryStoredHistoryScope)
        throws -> OrdinaryStoredHistoryScope {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            let prefix = try requireDirectProjectMemoryOwner(scope, on: connection)
            let table = "\(prefix)_memory_chunks"
            if try Self.hasDirectProjectMemory(table, on: connection) { return scope }
            var prepared: OrdinaryStoredHistoryScope?
            try connection.transaction(.immediate) {
                let currentPrefix = try requireDirectProjectMemoryOwner(scope, on: connection)
                try ProjectMemoryStore.createSchema(connection, prefix: currentPrefix)
                guard let stamp = localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation)
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                prepared = OrdinaryStoredHistoryScope(owner: scope.owner, storage: stamp)
            }
            guard let prepared, localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation)
                    == prepared.storage else { throw OrdinaryStoredHistoryReadError.storageChanged }
            return prepared
        }
    }

    /// - Input: the same admitted scope whose memory an asynchronous context read is about to use.
    /// - Output: no value or explicit storage/owner/schema failure before inspecting the chat feed.
    /// - What: verify the existing memory table without opening a project manager or performing DDL.
    /// - Dependencies: same prepared connection and the exact owner.
    package func requirePreparedDirectProjectMemory(_ scope: OrdinaryStoredHistoryScope) throws {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            let prefix = try requireDirectProjectMemoryOwner(scope, on: connection)
            guard try Self.hasDirectProjectMemory("\(prefix)_memory_chunks", on: connection)
            else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        }
    }

    /// - Input: exact admitted owner and the already owner-filtered authored sources.
    /// - Output: same-chat chunks and number of newly recorded facts.
    /// - What: recheck the unchanged cookie and exact stored owner with the ordinary DML, never create a table.
    /// - Dependencies: prepared connection and ProjectMemoryStore.collectChatMemory.
    package func collectPreparedDirectProjectMemory(_ rows: [ProjectMemoryExtraction.SourceMessage],
                                                     scope: OrdinaryStoredHistoryScope)
        throws -> ([ProjectMemoryChunk], Int) {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: ([ProjectMemoryChunk], Int)?
            try connection.transaction(.immediate) {
                let prefix = try requireDirectProjectMemoryOwner(scope, on: connection)
                guard try Self.hasDirectProjectMemory("\(prefix)_memory_chunks", on: connection)
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                result = try ProjectMemoryStore(db: connection, prefix: prefix)
                    .collectChatMemory(rows, project: scope.owner.storedDirectory, session: scope.owner.sessionID)
            }
            guard let result, localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation)
                    == scope.storage else { throw OrdinaryStoredHistoryReadError.storageChanged }
            return result
        }
    }

    /// - Input: settled project owner and its unchanged database cookie.
    /// - Output: a reader for the existing graph only, or nil when the graph has not been indexed.
    /// - What: never open another database or create graph tables during outgoing context assembly.
    /// - Dependencies: exact persisted owner and SQLite catalog.
    package func existingDirectContextCodeIndex(_ scope: OrdinaryStoredHistoryScope) throws -> CodeIndexStore? {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            return try existingDirectContextCodeIndex(scope, on: connection)
        }
    }

    /// - Input: exact admitted project scope, its verified index records and graph queries.
    /// - Output: graph hits from the existing and fresh namespace, or nil if absent or stale.
    /// - What: read one SQLite snapshot under owner/lifecycle validation, without DDL, pruning or reindexing.
    /// - Dependencies: CodeIndexStore and the same prepared connection.
    package func searchExistingDirectContextGraph(_ scope: OrdinaryStoredHistoryScope,
                                                   records: [FileIndexRecord], query: String,
                                                   focusQuery: String, limit: Int) throws -> [CodeSearchHit]? {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var hits: [CodeSearchHit]?
            try connection.transaction(.deferred) {
                guard let store = try existingDirectContextCodeIndex(scope, on: connection) else { return }
                hits = try CodeIndexService.searchExisting(store: store, records: records,
                                                           query: query, focusQuery: focusQuery, limit: limit)
            }
            _ = try requireDirectProjectMemoryOwner(scope, on: connection)
            return hits
        }
    }

    /// - Input: exact admitted scope and retained lifecycle connection.
    /// - Output: an existing complete graph only; nil is not a request to create one.
    /// - What: verify the exact owner and graph catalog in the supplied connection.
    /// - Dependencies: SQLite catalog and localCommandStorageStamp.
    private func existingDirectContextCodeIndex(_ scope: OrdinaryStoredHistoryScope,
                                                on connection: Connection) throws -> CodeIndexStore? {
        _ = try requireDirectProjectMemoryOwner(scope, on: connection)
        let graphTable = try Self.pointTable(connection, root: scope.owner.storedDirectory, base: "code_files")
        let prefix = String(graphTable.dropLast("_code_files".count))
        let count = try connection.scalar("""
            SELECT count(*) FROM sqlite_master WHERE type = 'table'
              AND name COLLATE BINARY IN (?, ?, ?)
            """, "\(prefix)_code_files", "\(prefix)_code_symbols", "\(prefix)_code_edges") as? Int64
        guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation)
                == scope.storage else { throw OrdinaryStoredHistoryReadError.storageChanged }
        guard count == 3 else { return nil }
        return CodeIndexStore(db: connection, tablePrefix: prefix)
    }

    /// - Input: one saved project scope and the current connection, with lifecycle ownership retained.
    /// - Output: exact project namespace or denial, never a normalized alias or selected-workspace fallback.
    /// - What: validate cookie, stored directory, project identifier and its persisted route before any DDL or DML.
    /// - Dependencies: PassiveVisualHistorySQL and localCommandStorageStamp.
    private func requireDirectProjectMemoryOwner(_ scope: OrdinaryStoredHistoryScope, on connection: Connection)
        throws -> String {
        let owner = scope.owner
        let root = owner.storedDirectory
        guard root.hasPrefix("/"), root != "/", PassiveVisualHistorySQL.isDirectory(root),
              !owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation)
                == scope.storage else { throw OrdinaryStoredHistoryReadError.storageChanged }
        let exact = try connection.scalar("""
            SELECT 1 FROM sessions WHERE id = ? COLLATE BINARY AND project_id = ? COLLATE BINARY LIMIT 1
            """, owner.sessionID, owner.storedProjectID)
        guard exact as? Int64 == 1,
              try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID, projectRoot: root,
                                                       directory: root)
        else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
        let table = try Self.pointTable(connection, root: root, base: "memory_chunks")
        if try Self.hasDirectProjectMemory(table, on: connection) {
            return String(table.dropLast("_memory_chunks".count))
        }
        return ProjectTableNamespace.tablePrefix(projectID: root)
    }

    /// - Input: exact namespace table name and the prepared connection.
    /// - Output: true only when that physical table already exists.
    /// - What: avoid an unnecessary write transaction when reusing a warm namespace.
    /// - Dependencies: SQLite catalog binary equality.
    private static func hasDirectProjectMemory(_ table: String, on connection: Connection) throws -> Bool {
        try connection.scalar("""
            SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? COLLATE BINARY LIMIT 1
            """, table) as? Int64 == 1
    }
}
