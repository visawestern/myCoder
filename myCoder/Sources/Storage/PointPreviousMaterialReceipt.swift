import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: exact saved owner/storage, current raw authored user and requested point mode.
    /// - Output: bounded prior saved compiled-material order, empty if no valid local receipt.
    /// - What: never use the visible feed or reconstruct missing material. This is ordering
    ///   evidence only, not physical provider submission, cache hit, or tool authority.
    /// - Dependencies: SQLite read transaction, exact point request/event serializer.
    package func readPreviousPointMaterialReceipt(owner: OrdinaryStoredHistoryOwner,
                                                  expectedStorage: LocalCommandStorageStamp,
                                                  currentUserID: String, rawAuthoredText: String,
                                                  currentRequestID: String, mode: ContextMode) throws -> [PointRequestSnapshot.Material] {
        try Task.checkCancellation()
        guard mode != .normal, !owner.sessionID.isEmpty, !currentUserID.isEmpty, !currentRequestID.isEmpty,
              [owner.sessionID, owner.storedProjectID, owner.storedDirectory, currentUserID, currentRequestID]
                .allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= 4096 }),
              rawAuthoredText.utf8.count <= 65_536 else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        // The existing point event writer requires directory == registered
        // project key. No aliases or missing standalone event are reconstructed.
        guard owner.storedProjectID.utf8.elementsEqual(owner.storedDirectory.utf8),
              !owner.storedProjectID.isEmpty else { return [] }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var materials: [PointRequestSnapshot.Material] = []
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                guard try connection.scalar("""
                    SELECT 1 FROM main.sessions WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY
                      AND directory=? COLLATE BINARY AND typeof(id)='text' AND typeof(project_id)='text' AND typeof(directory)='text'
                    """, owner.sessionID, owner.storedProjectID, owner.storedDirectory) as? Int64 == 1
                else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
                try PointPreviousMaterialSQL.verifyIndexes(connection)
                let current = try PointPreviousMaterialSQL.latestHuman(connection, session: owner.sessionID,
                    userID: currentUserID, raw: rawAuthoredText)
                materials = try PointPreviousMaterialSQL.previous(connection, owner: owner, current: current,
                    currentRequestID: currentRequestID, mode: mode)
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try Task.checkCancellation()
            return materials
        }
    }
}

extension DatabaseBridge {
    /// - Input: already captured saved owner/stamp and current authored row identity.
    /// - Output: prior bounded digest order or explicit read failure.
    /// - What: read on the existing storage queue, never restore historical bodies.
    /// - Dependencies: DatabaseManager read-only previous receipt.
    package func preparePreviousPointMaterialReceipt(owner: OrdinaryStoredHistoryOwner,
                                                     expectedStorage: LocalCommandStorageStamp,
                                                     currentUserID: String, rawAuthoredText: String,
                                                     currentRequestID: String, mode: ContextMode) async throws -> [PointRequestSnapshot.Material] {
        try Task.checkCancellation()
        let manager = db
        let result: [PointRequestSnapshot.Material] = try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    continuation.resume(returning: try manager.readPreviousPointMaterialReceipt(owner: owner,
                        expectedStorage: expectedStorage, currentUserID: currentUserID, rawAuthoredText: rawAuthoredText,
                        currentRequestID: currentRequestID, mode: mode))
                } catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        guard manager.localCommandStorageStamp(expectedGeneration: expectedStorage.generation) == expectedStorage
        else { throw OrdinaryStoredHistoryReadError.storageChanged }
        return result
    }
}

private enum PointPreviousMaterialSQL {
    struct Current {
        let rowID: Int64
        let createdAt: Int64
    }

    /// - Input: same saved owner transaction and raw current user identity.
    /// - Output: newest physical user locator, or explicit refusal.
    /// - What: protect prior order against edits or a later assistant/user row.
    /// - Dependencies: exact BLOB comparison and session chronological index.
    static func latestHuman(_ db: Connection, session: String, userID: String, raw: String) throws -> Current {
        let query = try db.prepare("""
            SELECT rowid,created_at,CASE WHEN length(CAST(id AS BLOB))<=4096 THEN CAST(id AS BLOB) END,
              CASE WHEN role='user' COLLATE BINARY THEN
                CASE WHEN length(CAST(content AS BLOB))<=65536 THEN CAST(content AS BLOB) END END,
              typeof(id)='text' AND typeof(role)='text' AND typeof(content)='text'
                 AND typeof(is_streaming)='integer' AND is_streaming=0
            FROM main.messages WHERE session_id=? COLLATE BINARY ORDER BY created_at DESC,rowid DESC LIMIT 1
            """, session)
        guard let row = try query.failableNext(), row.count == 5,
              let id = DatabaseManager.strictPointTaskText(row[2]), id.utf8.elementsEqual(userID.utf8),
              let content = DatabaseManager.strictPointTaskText(row[3]), content.utf8.elementsEqual(raw.utf8),
              let locator = row[0] as? Int64, locator > 0, let created = row[1] as? Int64,
              row[4] as? Int64 == 1, try query.failableNext() == nil
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return .init(rowID: locator, createdAt: created)
    }

    /// - Input: the same SQLite read transaction used for the receipt.
    /// - Output: exact expected lookup indexes or an explicit refusal.
    /// - What: missing or malformed index definitions must not silently turn a
    ///   bounded locator lookup into an unbounded owner-log scan.
    /// - Dependencies: SQLite schema catalogue and existing startup index DDL.
    static func verifyIndexes(_ db: Connection) throws {
        let expected = [
            "messages_passive_user_anchor_order":
                "CREATE INDEX messages_passive_user_anchor_order ON messages(session_id, created_at) WHERE role = 'user' COLLATE BINARY",
            "point_task_request_user":
                "CREATE INDEX point_task_request_user ON point_task_log(session_id,user_id,project_root) WHERE kind='request'",
            "point_task_once":
                "CREATE UNIQUE INDEX point_task_once ON point_task_log(session_id, request_id, kind) WHERE kind IN ('request','statement','interrupted')"
        ]
        for (name, ddl) in expected {
            guard let actual = try db.scalar("SELECT sql FROM main.sqlite_schema WHERE type='index' AND name=? COLLATE BINARY", name) as? String,
                  actual.components(separatedBy: .whitespacesAndNewlines).joined().utf8.elementsEqual(
                    ddl.components(separatedBy: .whitespacesAndNewlines).joined().utf8)
            else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        }
    }

    // The optional user-only index is mandatory for this advisory lookup;
    // absence refuses reuse rather than scanning arbitrarily many assistant rows.
    // Materialize at most 96 prior locators. Choose the latest metadata
    // receipt, ambiguous metadata or indexed request event for that user.
    // The event existence branch only prevents fallback; its root is never
    // accepted as authority. Exact project and request are proved below.
    private static let previousSQL = """
        WITH recent AS MATERIALIZED (
          SELECT rowid AS physical_rowid,created_at FROM main.messages INDEXED BY messages_passive_user_anchor_order
          WHERE session_id=? COLLATE BINARY AND role='user' COLLATE BINARY
            AND (created_at<? OR (created_at=? AND rowid<?))
          ORDER BY created_at DESC,rowid DESC LIMIT 96
        ), candidate AS (
          SELECT recent.physical_rowid FROM recent JOIN main.messages m ON m.rowid=recent.physical_rowid
          WHERE CASE WHEN m.metadata IS NULL THEN 0
            WHEN typeof(m.metadata)<>'text' THEN 1
            WHEN length(CAST(m.metadata AS BLOB))>262144 THEN 1
            WHEN json_valid(m.metadata)<>1 THEN 1
            ELSE CASE WHEN json_type(m.metadata)<>'object'
                OR ifnull(json_type(m.metadata,'$.sendInfo'),'null') NOT IN ('object','null')
                OR ifnull(json_type(m.metadata,'$.metadataBeforeInterruption'),'null')<>'null'
                OR ifnull(json_type(m.metadata,'$.sendInfo.pointRequest'),'null')<>'null'
                OR ifnull(json_type(m.metadata,'$.pointRequest'),'null')<>'null' THEN 1 ELSE 0 END
            END=1 OR EXISTS (
              SELECT 1 FROM main.point_task_log e INDEXED BY point_task_request_user
              WHERE e.session_id=? COLLATE BINARY AND e.user_id=m.id COLLATE BINARY AND e.kind='request'
            )
          ORDER BY recent.created_at DESC,recent.physical_rowid DESC LIMIT 1
        )
        SELECT CASE WHEN length(CAST(m.id AS BLOB))<=4096 THEN CAST(m.id AS BLOB) END,
          CASE WHEN length(CAST(m.content AS BLOB))<=65536 THEN CAST(m.content AS BLOB) END,
          CASE WHEN length(CAST(m.metadata AS BLOB))<=262144 THEN CAST(m.metadata AS BLOB) END,
          typeof(m.id)='text' AND typeof(m.content)='text' AND typeof(m.metadata)='text'
        FROM candidate c JOIN main.messages m ON m.rowid=c.physical_rowid
        """

    /// - Input: current human locator, exact saved owner and mode.
    /// - Output: only bounded material hashes/labels of a verified saved compiled request.
    /// - What: pick the latest metadata or event-backed candidate, then prove
    ///   its exact indexed request; never reuse earlier order if it is invalid.
    /// - Dependencies: strict BLOB UTF-8, MessageMetadataCodec and event proof.
    static func previous(_ db: Connection, owner: OrdinaryStoredHistoryOwner, current: Current,
                         currentRequestID: String, mode: ContextMode) throws -> [PointRequestSnapshot.Material] {
        let query = try db.prepare(previousSQL, owner.sessionID, current.createdAt, current.createdAt, current.rowID,
            owner.sessionID)
        guard let row = try query.failableNext(), row.count == 4, row[3] as? Int64 == 1,
              let user = DatabaseManager.strictPointTaskText(row[0]), !user.isEmpty, !user.utf8.contains(0),
              let prompt = DatabaseManager.strictPointTaskText(row[1]),
              let metadata = DatabaseManager.strictPointTaskText(row[2]), !metadata.utf8.contains(0),
              try query.failableNext() == nil, let receipt = unambiguousReceipt(metadata),
              receipt.mode == mode, receipt.requestID.utf8.count <= 4096, !receipt.requestID.utf8.contains(0),
              receipt.assistantID.utf8.count <= 4096, !receipt.assistantID.utf8.contains(0),
              !receipt.requestID.utf8.elementsEqual(currentRequestID.utf8),
              receipt.belongs(to: owner.sessionID, projectRoot: owner.storedDirectory == ChatSession.standaloneProjectKey
                ? "" : owner.storedDirectory, userID: user, prompt: prompt),
              valid(receipt.materials),
              try matchesEvent(db, owner: owner, receipt: receipt, user: user, prompt: prompt)
        else { return [] }
        return receipt.materials
    }

    /// - Input: bounded raw metadata of the newest selected row.
    /// - Output: typed saved point receipt, never recovered or malformed metadata.
    /// - What: this is an advisory local order proof, not historical recovery.
    /// - Dependencies: the existing envelope and legacy message metadata codec.
    private static func unambiguousReceipt(_ metadata: String) -> PointRequestSnapshot? {
        do {
            guard let object = try JSONSerialization.jsonObject(with: Data(metadata.utf8)) as? [String: Any],
                  object["metadataBeforeInterruption"] == nil else { return nil }
            if let sendInfo = object["sendInfo"], !(sendInfo is NSNull), !(sendInfo is [String: Any]) { return nil }
            let decoded = MessageMetadataCodec.decode(metadata)
            return decoded.wasInterrupted ? nil : decoded.sendInfo?.pointRequest
        } catch {
            return nil
        }
    }

    /// - Input: selected saved metadata and original raw prompt.
    /// - Output: exact existing event for that request, or false without fallback.
    /// - What: use the existing unique partial request index once, never scan
    ///   per-owner events for each candidate; malformed/missing/foreign denies.
    /// - Dependencies: point_task_once, strict UTF8, PointTaskEvent.
    private static func matchesEvent(_ db: Connection, owner: OrdinaryStoredHistoryOwner,
                                     receipt: PointRequestSnapshot, user: String, prompt: String) throws -> Bool {
        let query = try db.prepare("""
            SELECT CASE WHEN length(CAST(event_id AS BLOB))<=4096 THEN CAST(event_id AS BLOB) END,
              CASE WHEN length(CAST(project_root AS BLOB))<=4096 THEN CAST(project_root AS BLOB) END,
              CASE WHEN length(CAST(user_id AS BLOB))<=4096 THEN CAST(user_id AS BLOB) END,
              CASE WHEN length(CAST(assistant_id AS BLOB))<=4096 THEN CAST(assistant_id AS BLOB) END,
              CASE WHEN typeof(payload)='blob' AND length(payload)<=16384 THEN payload END,
              typeof(event_id)='text' AND typeof(project_root)='text' AND typeof(user_id)='text' AND typeof(assistant_id)='text'
            FROM main.point_task_log INDEXED BY point_task_once
            WHERE session_id=? COLLATE BINARY AND request_id=? COLLATE BINARY
              AND kind='request' AND kind IN ('request','statement','interrupted') LIMIT 2
            """, owner.sessionID, receipt.requestID)
        guard let row = try query.failableNext(), row.count == 6, row[5] as? Int64 == 1,
              let id = DatabaseManager.strictPointTaskText(row[0]),
              let root = DatabaseManager.strictPointTaskText(row[1]), root.utf8.elementsEqual(owner.storedProjectID.utf8),
              let eventUser = DatabaseManager.strictPointTaskText(row[2]), eventUser.utf8.elementsEqual(user.utf8),
              let assistant = DatabaseManager.strictPointTaskText(row[3]), assistant.utf8.elementsEqual(receipt.assistantID.utf8),
              let payload = row[4] as? Blob, try query.failableNext() == nil else { return false }
        do {
            let event = try JSONDecoder().decode(PointTaskEvent.self, from: Data(payload.bytes))
            return event.id.uuidString.utf8.elementsEqual(id.utf8) && event.kind == .request
                && event.requestID.utf8.elementsEqual(receipt.requestID.utf8)
                && event.sourceID.utf8.elementsEqual(user.utf8)
                && event.occurredAt == receipt.recordedAt
                && event.detail.utf8.elementsEqual(PointTaskEvent.excerpt(prompt).utf8)
        } catch {
            // Unknown historical event never supplies ordering evidence.
            return false
        }
    }

    /// - Input: decoded compact material receipt.
    /// - Output: whether every bounded key/fingerprint is a unique digest reference.
    /// - What: never pass malformed historical data as reusable material.
    /// - Dependencies: PointRequestSnapshot.digest and bounded receipt format.
    private static func valid(_ materials: [PointRequestSnapshot.Material]) -> Bool {
        materials.count <= 96 && Set(materials.map(\.key)).count == materials.count && materials.allSatisfy {
            let fingerprintValid = $0.status == .missing ? $0.fingerprint.isEmpty : isDigest($0.fingerprint)
            return isDigest($0.key) && fingerprintValid && $0.label.utf8.count <= 4096
                && $0.label.utf8.elementsEqual(PointTaskEvent.excerpt($0.label).utf8)
        }
    }
    /// - Input: persisted comparison digest.
    /// - Output: true only for canonical SHA-256 base64.
    /// - What: reject malformed comparison keys without normalizing them.
    /// - Dependencies: Foundation base64.
    private static func isDigest(_ value: String) -> Bool {
        guard let bytes = Data(base64Encoded: value), bytes.count == 32 else { return false }
        return bytes.base64EncodedString().utf8.elementsEqual(value.utf8)
    }
}
