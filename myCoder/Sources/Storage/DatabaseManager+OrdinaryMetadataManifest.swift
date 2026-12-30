import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: actual already saved composer scope before the new human row exists.
    /// - Output: bounded existing manifest index metadata from exactly that registered owner.
    /// - What: read only fixed markers, reject owner/route/generation changes; never provision a cold index.
    /// - Dependencies: existing exact owner, read-only stamp and manifest metadata projection.
    package func readTaskGuidanceOwnedStackManifestRecords(scope: OrdinaryStoredHistoryScope) throws -> [FileIndexRecord]? {
        let owner = scope.owner
        let root = owner.storedDirectory
        guard !Task.isCancelled, root.hasPrefix("/"), root != "/",
              owner.storedProjectID.utf8.elementsEqual(root.utf8),
              ProjectFileIndexStore.owner(projectPath: root).utf8.elementsEqual(owner.storedProjectID.utf8) else { return nil }
        return try lifecycleLock.withLock {
            guard let connection = db else { return nil }
            var candidates: [FileIndexRecord]?
            var observed: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage,
                      let stamp = try PassiveVisualHistorySQL.readStamp(connection),
                      try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID,
                        projectRoot: root, directory: root),
                      try connection.scalar("SELECT 1 FROM main.sessions s JOIN main.projects p "
                        + "ON p.id=s.project_id COLLATE BINARY WHERE s.id=? COLLATE BINARY "
                        + "AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY "
                        + "AND p.path=? COLLATE BINARY AND p.archived_at IS NULL "
                        + "AND typeof(s.is_archived)='integer' AND s.is_archived=0 "
                        + "AND s.parent_session_id IS NULL AND s.subagent_status IS NULL LIMIT 1",
                        owner.sessionID, owner.storedProjectID, root, root) as? Int64 == 1 else { return }
                candidates = try Self.existingOrdinaryManifestIndex(connection, root: root)
                observed = stamp
            }
            guard !Task.isCancelled, let observed,
                  try PassiveVisualHistorySQL.readStamp(connection) == observed,
                  localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
            else { return nil }
            return candidates
        }
    }

    /// - Input: the actual pre-POST H05 authored proof, captured ordinary owner and exact human text.
    /// - Output: bounded metadata-only manifest index candidates for that still-current project.
    /// - What: read exact existing registered root/route and initial human/shell pair, then only
    ///   fixed marker metadata from its existing table; never load indexed text, provision a table or dispatch.
    /// - Dependencies: wireOwnedPair, exact suffix check, existing project index namespace.
    package func readOrdinaryMetadataManifestRecords(proof: OrdinaryWireAuthoredProof,
        owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
        userID: Data, assistantID: Data, rawPrompt: String) throws -> [FileIndexRecord]? {
        guard !Task.isCancelled, proof.owner == owner, proof.storage == expectedStorage,
              Data(proof.userID.utf8) == userID, Data(proof.assistantID.utf8) == assistantID,
              proof.knownNotices.isEmpty, proof.placeholderBody.isEmpty, rawPrompt.utf8.count <= 65_536,
              owner.storedDirectory.hasPrefix("/"), owner.storedDirectory != "/",
              owner.storedProjectID.utf8.elementsEqual(owner.storedDirectory.utf8),
              ProjectFileIndexStore.owner(projectPath: owner.storedDirectory).utf8
                .elementsEqual(owner.storedProjectID.utf8) else { return nil }
        return try lifecycleLock.withLock {
            guard let connection = db else { return nil }
            var candidates: [FileIndexRecord]?
            var observed: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation)
                        == expectedStorage,
                      let stamp = try PassiveVisualHistorySQL.readStamp(connection),
                      try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID,
                        projectRoot: owner.storedDirectory, directory: owner.storedDirectory),
                      try Self.isBoundOrdinaryMetadataPair(connection, proof: proof) else { return }
                let pair = try wireOwnedPair(connection, owner: owner, userID: proof.userID,
                    assistantID: proof.assistantID, includeAssistantParts: false)
                guard pair.userRowID == proof.userRowID, pair.assistantRowID == proof.assistantRowID,
                      pair.authoredHash == proof.authoredHash, pair.authoredBody.utf8.elementsEqual(rawPrompt.utf8),
                      !pair.finished, !pair.hadUsage else { return }
                try verifyOrdinaryWireClaimSuffix(connection, owner: owner, proof: proof)
                candidates = try Self.existingOrdinaryManifestIndex(connection, root: owner.storedDirectory)
                observed = stamp
            }
            guard !Task.isCancelled, let observed,
                  try PassiveVisualHistorySQL.readStamp(connection) == observed,
                  localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation)
                    == expectedStorage else { return nil }
            return candidates
        }
    }

    /// - Input: same read transaction and actual initial physical H05 pair.
    /// - Output: true only for a bounded text-only human and untouched assistant shell.
    /// - What: prevent reading oversized/malformed parts or an already dispatched/reclaimed attempt.
    /// - Dependencies: exact BINARY row IDs and fixed SQL bounds.
    private static func isBoundOrdinaryMetadataPair(_ db: Connection, proof: OrdinaryWireAuthoredProof) throws -> Bool {
        try db.scalar("""
            SELECT 1 FROM main.messages u JOIN main.messages a ON a.session_id=u.session_id COLLATE BINARY
            WHERE u.rowid=? AND a.rowid=? AND u.id=? COLLATE BINARY AND a.id=? COLLATE BINARY
              AND u.session_id=? COLLATE BINARY AND u.role='user' COLLATE BINARY AND a.role='assistant' COLLATE BINARY
              AND typeof(u.content)='text' AND length(CAST(u.content AS BLOB))<=65536
              AND typeof(a.content)='text' AND length(CAST(a.content AS BLOB))=0 AND a.is_finished=0
              AND (a.reasoning IS NULL OR length(CAST(a.reasoning AS BLOB))=0)
              AND u.parent_message_id IS NULL AND u.edit_of_message_id IS NULL
              AND a.parent_message_id IS NULL AND a.edit_of_message_id IS NULL
              AND (SELECT COUNT(*) FROM main.message_parts p WHERE p.message_id=u.id COLLATE BINARY)=1
              AND EXISTS (SELECT 1 FROM main.message_parts p WHERE p.message_id=u.id COLLATE BINARY
                AND p.type='text' COLLATE BINARY AND p.sequence_order=0
                AND typeof(p.id)='text' AND length(CAST(p.id AS BLOB)) BETWEEN 1 AND 1024
                AND typeof(p.content)='text' AND CAST(p.content AS BLOB)=CAST(u.content AS BLOB)
                AND p.tool_name IS NULL AND p.tool_args IS NULL AND p.tool_result IS NULL AND p.tool_call_id IS NULL)
              AND NOT EXISTS (SELECT 1 FROM main.ordinary_wire_ledger l
                WHERE l.assistant_id=a.id COLLATE BINARY AND l.is_current=1)
            LIMIT 1
            """, proof.userRowID, proof.assistantRowID, proof.userID, proof.assistantID,
                 proof.owner.sessionID) as? Int64 == 1
    }

    /// - Input: prepared connection and exact already registered project root.
    /// - Output: at most sixteen existing manifest metadata rows, nil for absent/ambiguous index.
    /// - What: query fixed marker names only; never select indexed text or create the cold project index.
    /// - Dependencies: ProjectFileIndexStore deterministic catalog name and SQL metadata projection.
    private static func existingOrdinaryManifestIndex(_ db: Connection, root: String) throws -> [FileIndexRecord]? {
        let table = ProjectFileIndexStore.tableName(projectPath: root)
        guard try db.scalar("""
            SELECT COUNT(*) FROM main.sqlite_schema WHERE type='table' AND name COLLATE BINARY IN (?,?)
            """, table, table + "_meta") as? Int64 == 2 else { return nil }
        let markers = ["Package.swift", "Cargo.toml", "pyproject.toml", "go.mod"]
        let predicates = markers.map { _ in "(path=? COLLATE BINARY OR substr(path,-length(?))=? COLLATE BINARY)" }
        var bindings: [Binding?] = []
        for marker in markers {
            bindings += [marker, "/" + marker, "/" + marker]
        }
        let statement = try db.prepare("""
            SELECT CASE WHEN typeof(path)='text' AND length(CAST(path AS BLOB))<=4096 THEN CAST(path AS BLOB) END,
              CASE WHEN typeof(hash)='text' AND length(CAST(hash AS BLOB))<=256 THEN CAST(hash AS BLOB) END,
              size,mtime,
              CASE WHEN typeof(language)='text' AND length(CAST(language AS BLOB))<=128 THEN CAST(language AS BLOB) END
            FROM main.\(table)
            WHERE \(predicates.joined(separator: " OR ")) ORDER BY path COLLATE BINARY LIMIT 17
            """, bindings)
        var result: [FileIndexRecord] = []
        while let row = try statement.failableNext() {
            guard result.count < 16, row.count == 5, let path = exactManifestText(row[0]),
                  let hash = exactManifestText(row[1]), let rawSize = row[2] as? Int64,
                  rawSize >= 0, let size = Int(exactly: rawSize),
                  let modified = (row[3] as? Double) ?? (row[3] as? Int64).map(Double.init),
                  modified.isFinite, let language = exactManifestText(row[4]) else { return nil }
            result.append(.init(path: path, hash: hash, size: size, lastModified: modified, language: language))
        }
        return result
    }

    /// - Input: bounded SQLite BLOB projected from one indexed metadata field.
    /// - Output: original UTF-8 string or nil.
    /// - What: reject malformed, NUL-bearing or lossy text.
    /// - Dependencies: SQLite.Blob and Foundation UTF-8.
    private static func exactManifestText(_ value: Binding?) -> String? {
        guard let blob = value as? Blob, !blob.bytes.contains(0),
              let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { return nil }
        return text
    }
}
