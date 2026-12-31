import Foundation
import SQLite
import MyCoderCore

/// Independent unattended API session witness, not a mounted scene or H05 attempt.
package struct HeadlessTaskGuidanceStoredSession: Equatable, Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let rowID: Int64
    package let createdAtSeconds: Int64
    fileprivate let sessionIncarnation: Int64
    fileprivate let initialWriteStamp: PassiveVisualHistoryReadStamp

    /// - Input: freshly observed session before or after this attempt's legitimate own writes.
    /// - Output: exact physical session owner, independent of the initial write epoch.
    /// - What: initial epoch gates only the first INSERT; actual human/part guards own the terminal path.
    /// - Dependencies: byte-exact stored owner and retained physical row identity.
    fileprivate func sameIncarnation(_ other: Self) -> Bool {
        owner == other.owner && storage == other.storage
            && rowID == other.rowID && createdAtSeconds == other.createdAtSeconds
            && sessionIncarnation == other.sessionIncarnation
    }
}

extension DatabaseManager {
    /// - Input: exact addressed chat and retained startup generation.
    /// - Output: current physical saved session witness.
    /// - What: observe only the actual named unattended chat, not a selected UI scene.
    /// - Dependencies: lifecycle lock, exact SQL identity and storage stamp.
    package func readHeadlessTaskGuidanceSession(sessionID: String,
                                                expectedGeneration: DatabaseStartupReadReceipt)
        throws -> HeadlessTaskGuidanceStoredSession {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: HeadlessTaskGuidanceStoredSession?
            try connection.transaction(.deferred) {
                guard let stamp = localCommandStorageStamp(on: connection, expectedGeneration: expectedGeneration)
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                result = try HeadlessGuidanceSQL.session(connection, sessionID: sessionID, stamp: stamp)
            }
            guard let result,
                  localCommandStorageStamp(on: connection, expectedGeneration: expectedGeneration) == result.storage,
                  try PassiveVisualHistorySQL.readStamp(connection) == result.initialWriteStamp
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            return result
        }
    }

    /// - Input: original physical session and actual API-authored user row/text.
    /// - Output: exact bounded human observation for physical dispatch.
    /// - What: recheck session and authored evidence in one deferred transaction; cancellation always denies dispatch.
    /// - Dependencies: original owner and same exact human SQL used by atomic settlement.
    package func readHeadlessTaskGuidanceHuman(session: HeadlessTaskGuidanceStoredSession,
        userID: String, originalText: String) throws -> TaskGuidanceStoredHumanObservation {
        try Task.checkCancellation()
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: TaskGuidanceStoredHumanObservation?
            try connection.transaction(.deferred) {
                result = try currentHeadlessHuman(connection, session: session, userID: userID, originalText: originalText)
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: session.storage.generation) == session.storage
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try Task.checkCancellation()
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return result
        }
    }

    /// - Input: same current transaction and retained physical headless session.
    /// - Output: no value or explicit identity/storage refusal.
    /// - What: storage stamp and physical session incarnation must both match before a read or write.
    /// - Dependencies: exact indexed session SQL and same connection.
    func requireHeadlessSession(_ connection: Connection, _ session: HeadlessTaskGuidanceStoredSession) throws {
        guard localCommandStorageStamp(on: connection, expectedGeneration: session.storage.generation) == session.storage,
              try HeadlessGuidanceSQL.session(connection, sessionID: session.owner.sessionID, stamp: session.storage)
                .sameIncarnation(session)
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
    }

    /// - Input: same transaction, original session and exact human identifier/content.
    /// - Output: bounded newest actual finished plain human and its display part.
    /// - What: require the real session plus unchanged initial no-metadata, no-attachment human.
    /// - Dependencies: identical bounded GA1 human reader; no assistant shell or H05.
    func currentHeadlessHuman(_ connection: Connection, session: HeadlessTaskGuidanceStoredSession,
                              userID: String, originalText: String) throws -> TaskGuidanceStoredHumanObservation {
        try requireHeadlessSession(connection, session)
        let owner = session.owner
        try TaskGuidanceHumanSQL.validate(owner: owner, userID: userID, expectation: .exact(originalText))
        let row = try TaskGuidanceHumanSQL.latest(owner: owner, userID: userID,
            expectation: .exact(originalText), connection: connection)
        guard row.record.isFinished, row.record.metadata == nil, try connection.scalar("""
            SELECT 1 FROM main.messages WHERE rowid=? AND id=? COLLATE BINARY AND session_id=? COLLATE BINARY
              AND parent_message_id IS NULL AND edit_of_message_id IS NULL
            """, row.rowID, userID, owner.sessionID) as? Int64 == 1
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let parts = try TaskGuidanceHumanSQL.textParts(userID: userID, rawText: row.record.content, connection: connection)
        return .init(owner: owner, storage: session.storage, rowID: row.rowID,
            createdAtSeconds: row.createdAtSeconds, record: row.record, parts: parts)
    }
}

extension DatabaseBridge {
    /// - Input: exact original named session, preassigned actual API human ID and actual plain text.
    /// - Output: committed physical authored row/part observation.
    /// - What: validate session and insert only a new human and its one display part in one immediate transaction.
    ///   No generic upsert, deletion or cross-owner write can occur.
    /// - Dependencies: captured connection, existing display part encoder and bounded human proof.
    package func saveHeadlessTaskGuidanceUser(session: HeadlessTaskGuidanceStoredSession,
                                             userID: String, text: String) throws -> TaskGuidanceStoredHumanObservation {
        try Task.checkCancellation()
        try TaskGuidanceHumanSQL.validate(owner: session.owner, userID: userID, expectation: .exact(text))
        return try db.lifecycleLock.withLock {
            guard let connection = db.db else { throw DatabaseError.notInitialized }
            var result: TaskGuidanceStoredHumanObservation?
            try connection.transaction(.immediate) {
                try db.requireHeadlessSession(connection, session)
                guard try PassiveVisualHistorySQL.readStamp(connection) == session.initialWriteStamp
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                try Task.checkCancellation()
                try HeadlessGuidanceSQL.insertNewMessage(connection, session: session, id: userID,
                    role: "user", body: text, usage: nil)
                try saveMessagePart(.text(text), messageId: userID, sequenceOrder: 0) {
                    id, parent, type, body, toolName, toolArgs, toolResult, toolCallID, order in
                    try connection.run("""
                        INSERT INTO main.message_parts(id,message_id,type,content,tool_name,tool_args,tool_result,tool_call_id,sequence_order)
                        VALUES(?,?,?,?,?,?,?,?,?)
                        """, id, parent, type, body, toolName, toolArgs, toolResult, toolCallID, Int64(order))
                }
                try HeadlessGuidanceSQL.updateSession(connection, session: session, withUsage: false)
                result = try db.currentHeadlessHuman(connection, session: session, userID: userID, originalText: text)
                try Task.checkCancellation()
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return result
        }
    }

    /// - Input: the original committed human witness, exact reserved assistant ID and terminal text/usage.
    /// - Output: committed new assistant, or complete rollback on changed owner/row/part.
    /// - What: recheck the physical newest human and write the reply in the same immediate transaction.
    ///   Local Stop can settle, but this write-only API never authorizes a provider request.
    /// - Dependencies: exact headless SQL, retained authored incarnation and session usage accounting.
    package func saveHeadlessTaskGuidanceReply(session: HeadlessTaskGuidanceStoredSession,
        authored: TaskGuidanceStoredHumanObservation, assistantID: String, text: String, usage: UsageCapture?) throws {
        guard authored.owner == session.owner, authored.storage == session.storage,
              !assistantID.isEmpty, !assistantID.utf8.contains(0), assistantID.utf8.count <= 4096,
              !assistantID.utf8.elementsEqual(authored.record.id.utf8), !text.isEmpty
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        try db.lifecycleLock.withLock {
            guard let connection = db.db else { throw DatabaseError.notInitialized }
            try connection.transaction(.immediate) {
                let current = try db.currentHeadlessHuman(connection, session: session,
                    userID: authored.record.id, originalText: authored.record.content)
                guard current.rowID == authored.rowID, current.createdAtSeconds == authored.createdAtSeconds,
                      current.parts.first.map({ Data($0.id.utf8) }) == authored.parts.first.map({ Data($0.id.utf8) })
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                try HeadlessGuidanceSQL.insertNewMessage(connection, session: session, id: assistantID,
                    role: "assistant", body: text, usage: usage)
                try HeadlessGuidanceSQL.updateSession(connection, session: session, withUsage: usage != nil)
                try db.requireHeadlessSession(connection, session)
            }
        }
    }
}

private enum HeadlessGuidanceSQL {
    /// - Input: current read connection, exact named chat and storage stamp.
    /// - Output: bounded saved physical session or explicit owner denial.
    /// - What: reject archived/child/foreign sessions and replacement row identity.
    ///   No project directory is read or granted by this text-only witness.
    /// - Dependencies: indexed BINARY session lookup and exact UTF-8 decoding.
    static func session(_ connection: Connection, sessionID: String, stamp: LocalCommandStorageStamp)
        throws -> HeadlessTaskGuidanceStoredSession {
        guard !sessionID.isEmpty, !sessionID.utf8.contains(0), sessionID.utf8.count <= 4096
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        try RoutedSessionIncarnationSchema.verifyMetadata(on: connection)
        let query = try connection.prepare("""
            SELECT s.rowid,s.created_at,CAST(s.id AS BLOB),
              CASE WHEN length(CAST(s.project_id AS BLOB))<=4096 THEN CAST(s.project_id AS BLOB) END,
              CASE WHEN length(CAST(s.directory AS BLOB))<=4096 THEN CAST(s.directory AS BLOB) END,
              i.incarnation
            FROM main.sessions s JOIN main.routed_session_incarnation i ON i.session_id=CAST(s.id AS BLOB)
            WHERE s.id=? COLLATE BINARY AND typeof(s.id)='text'
              AND typeof(s.project_id)='text' AND typeof(s.directory)='text'
              AND typeof(s.is_archived)='integer' AND s.is_archived=0
              AND s.parent_session_id IS NULL AND s.subagent_status IS NULL LIMIT 2
            """, sessionID)
        guard let row = try query.failableNext(), row.count == 6,
              let rowID = row[0] as? Int64, rowID > 0, let created = row[1] as? Int64,
              let incarnation = row[5] as? Int64, incarnation > 0,
              try identity(row[2]).utf8.elementsEqual(sessionID.utf8),
              try query.failableNext() == nil else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
        let project = try identity(row[3]), directory = try value(row[4])
        guard !directory.utf8.contains(0), let writeStamp = try PassiveVisualHistorySQL.readStamp(connection)
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return .init(owner: .init(sessionID: sessionID, storedProjectID: project, storedDirectory: directory),
            storage: stamp, rowID: rowID, createdAtSeconds: created,
            sessionIncarnation: incarnation, initialWriteStamp: writeStamp)
    }

    /// - Input: bounded SQL UTF-8 identity BLOB.
    /// - Output: nonempty NUL-free exact identifier, or denial.
    /// - What: no normalization or lossy conversion.
    /// - Dependencies: strict UTF-8 BLOB decoding.
    private static func identity(_ cell: Binding?) throws -> String {
        let text = try value(cell)
        guard !text.isEmpty, !text.utf8.contains(0) else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return text
    }

    /// - Input: bounded SQL BLOB value.
    /// - Output: exact UTF-8 text or denial.
    /// - What: refuse invalid bytes rather than guessing a scope.
    /// - Dependencies: Foundation UTF-8.
    private static func value(_ cell: Binding?) throws -> String {
        guard let blob = cell as? Blob, let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return text
    }

    /// - Input: retained transaction, exact new message ID, role/body and optional real usage.
    /// - Output: exactly one newly inserted row; duplicate or orphan IDs fail atomically.
    /// - What: never upsert an existing row and never delete existing parts.
    /// - Dependencies: indexed ID check, SQLite primary key and actual captured connection.
    static func insertNewMessage(_ connection: Connection, session: HeadlessTaskGuidanceStoredSession,
        id: String, role: String, body: String, usage: UsageCapture?) throws {
        guard try connection.scalar("SELECT 1 FROM main.messages WHERE id=? COLLATE BINARY LIMIT 1", id) == nil,
              try connection.scalar("SELECT 1 FROM main.message_parts WHERE message_id=? COLLATE BINARY LIMIT 1", id) == nil
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        try connection.run("""
            INSERT INTO main.messages(id,session_id,role,content,created_at,is_finished,is_streaming,
                model_id,provider_id,prompt_tokens,completion_tokens,cost_usd)
            VALUES(?,?,?,?,?,1,0,?,?,?,?,?)
            """, id, session.owner.sessionID, role, body, Int64(Date().timeIntervalSince1970),
            usage?.modelID, usage?.providerID, usage.map { Int64($0.promptTokens) },
            usage.map { Int64($0.completionTokens) }, usage?.costUSD)
        guard connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidRecord }
    }

    /// - Input: captured connection, same exact session and whether reply included usage.
    /// - Output: timestamp and, when relevant, actual message-derived usage totals.
    /// - What: preserve existing session accounting without a second connection or nested transaction.
    /// - Dependencies: exact session row identity and existing assistant usage columns.
    static func updateSession(_ connection: Connection, session: HeadlessTaskGuidanceStoredSession,
                              withUsage: Bool) throws {
        let now = Int64(Date().timeIntervalSince1970)
        if withUsage {
            let rows = try SQLiteSafeQuery.rows(connection.prepare("""
                SELECT COALESCE(SUM(COALESCE(prompt_tokens,0)+COALESCE(completion_tokens,0)),0),
                  CAST(COALESCE(SUM(cost_usd),0.0) AS REAL) FROM main.messages
                  WHERE session_id=? COLLATE BINARY AND role='assistant'
                """, session.owner.sessionID))
            guard rows.count == 1, let row = rows.first, row.count == 2,
                  let tokens = row[0] as? Int64, let cost = row[1] as? Double
            else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            try connection.run("""
                UPDATE main.sessions SET updated_at=?,tokens_used=?,cost_usd=?
                WHERE rowid=? AND created_at=? AND id=? COLLATE BINARY
                """, now, tokens, cost, session.rowID, session.createdAtSeconds, session.owner.sessionID)
        } else {
            try connection.run("""
                UPDATE main.sessions SET updated_at=? WHERE rowid=? AND created_at=? AND id=? COLLATE BINARY
                """, now, session.rowID, session.createdAtSeconds, session.owner.sessionID)
        }
        guard connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
    }
}
