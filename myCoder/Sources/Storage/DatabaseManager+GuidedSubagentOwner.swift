import Foundation
import CryptoKit
import SQLite
import MyCoderCore

/// Already admitted original physical human evidence, not a child request.
package struct CapturedGuidedParentHumanWitness: Sendable {
    fileprivate let owner: OrdinaryStoredHistoryOwner
    fileprivate let storage: LocalCommandStorageStamp
    fileprivate let userID: String
    fileprivate let rowID: Int64
    fileprivate let createdAtSeconds: Int64
    fileprivate let displayPartID: String
    fileprivate let bodyBytes: Int
    fileprivate let bodyDigest: Data
    fileprivate let allowsCompiledContext: Bool

    /// - Input: original actual authored row/part identity and unchanged original human text.
    /// - Output: bounded physical human witness or nil. No provider or phase authority.
    /// - What: prevent a recreated parent session from borrowing a prior live task's authored request.
    /// - Dependencies: exact bounded UTF-8 identity and content digest.
    package init?(owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp, userID: String,
                  rowID: Int64, createdAtSeconds: Int64, displayPartID: String, rawPrompt: String,
                  allowsCompiledContext: Bool) {
        let bytes = Data(rawPrompt.utf8)
        guard rowID > 0, !userID.isEmpty, !displayPartID.isEmpty,
              !userID.utf8.contains(0), !displayPartID.utf8.contains(0),
              !bytes.isEmpty, bytes.count <= 65_536 else { return nil }
        self.owner = owner
        self.storage = storage
        self.userID = userID
        self.rowID = rowID
        self.createdAtSeconds = createdAtSeconds
        self.displayPartID = displayPartID
        self.bodyBytes = bytes.count
        self.bodyDigest = Data(SHA256.hash(data: bytes))
        self.allowsCompiledContext = allowsCompiledContext
    }
}

/// Physical child ownership, including a fresh, independent parent-model
/// assignment row. A recreated child ID/rowid does not recreate its assignment.
package struct CapturedGuidedSubagentChildWitness: Sendable {
    package let parent: CapturedRoutedProjectRegistryWitness
    fileprivate let parentHuman: CapturedGuidedParentHumanWitness
    package let childID: String
    fileprivate let childRowID: Int64
    fileprivate let assignmentID: String
    fileprivate let assignmentRowID: Int64
    fileprivate let assignmentBytes: Int
    fileprivate let assignmentDigest: Data
}

extension DatabaseManager {
    /// - Input: admitted registered parent, fresh title and exact model-authored assignment.
    /// - Output: new child and independent assignment witness, only after one committed transaction.
    /// - What: check the exact parent/route and insert both rows atomically; never upsert a child or human message.
    /// - Dependencies: lifecycleLock, same SQLite connection, exact registered parent.
    package func createCapturedGuidedSubagent(parent: CapturedRoutedProjectRegistryWitness,
                                              human: CapturedGuidedParentHumanWitness, title: String,
                                              assignment: String) throws -> (ChatSession, CapturedGuidedSubagentChildWitness) {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            let owner = parent.owner
            let child = ChatSession(title: title, directory: owner.storedDirectory,
                parentSessionID: owner.sessionID, subagentStatus: "running")
            let assignmentID = UUID().uuidString
            let bytes = Data(assignment.utf8)
            let now = Int64(Date().timeIntervalSince1970)
            var result: CapturedGuidedSubagentChildWitness?
            try connection.transaction(.immediate) {
                guard try matchesGuidedParent(parent, human: human, on: connection)
                else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                let childRow = try connection.run(sessions.insert(sessionId <- child.id,
                    sessionProjectId <- owner.storedProjectID, sessionTitle <- title, sessionCreatedAt <- now,
                    sessionUpdatedAt <- now, sessionDirectory <- owner.storedDirectory,
                    sessionParentId <- owner.sessionID, sessionSubagentStatus <- "running"))
                let assignmentRow = try insertGuidedChildText(on: connection, id: assignmentID,
                    childID: child.id, text: assignment, now: now)
                let witness = CapturedGuidedSubagentChildWitness(parent: parent, parentHuman: human, childID: child.id,
                    childRowID: childRow, assignmentID: assignmentID, assignmentRowID: assignmentRow,
                    assignmentBytes: bytes.count, assignmentDigest: Data(SHA256.hash(data: bytes)))
                guard try matchesGuidedChild(witness, on: connection)
                else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                result = witness
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return (child, result)
        }
    }

    /// - Input: exact captured registered parent and original human row/display part.
    /// - Output: true only for the same live physical parent/human on a coherent read.
    /// - What: owner checks cannot rely solely on a reusable session rowid.
    /// - Dependencies: lifecycle lock and same-connection exact human/registry match.
    package func isCapturedGuidedParentCurrent(_ parent: CapturedRoutedProjectRegistryWitness,
                                               human: CapturedGuidedParentHumanWitness) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            try connection.transaction(.deferred) {
                current = try matchesGuidedParent(parent, human: human, on: connection)
            }
            return current && localCommandStorageStamp(on: connection, expectedGeneration: parent.storage.generation)
                == parent.storage
        }
    }

    /// - Input: independent fresh assignment witness and captured exact child.
    /// - Output: true only for its still-running registered physical parent and child on the same connection.
    /// - What: refuse mismatched route, storage, assignment contents or recreated physical row.
    /// - Dependencies: original parent registry and same-connection bounded read.
    package func isCapturedGuidedSubagentCurrent(_ witness: CapturedGuidedSubagentChildWitness,
                                                terminalFailed: Bool? = nil) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            try connection.transaction(.deferred) {
                current = try matchesGuidedChild(witness, on: connection,
                    status: terminalFailed.map { $0 ? "failed" : "done" } ?? "running")
            }
            return current && localCommandStorageStamp(on: connection, expectedGeneration: witness.parent.storage.generation)
                == witness.parent.storage
        }
    }

    /// - Input: exact captured child and observed completed one-shot provider round.
    /// - Output: no value or a refusal, never a write under a different/new child.
    /// - What: check owner/assignment/route inside the same immediate transaction as the insert.
    /// - Dependencies: fresh row UUID, immutable assignment witness and schema stamp.
    package func appendCapturedGuidedSubagentReply(_ text: String, to witness: CapturedGuidedSubagentChildWitness) throws {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try connection.transaction(.immediate) {
                guard try matchesGuidedChild(witness, on: connection) else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                _ = try insertGuidedChildText(on: connection, id: UUID().uuidString, childID: witness.childID,
                    text: text, now: Int64(Date().timeIntervalSince1970))
                guard try matchesGuidedChild(witness, on: connection) else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            }
        }
    }

    /// - Input: exact captured running child and observed terminal outcome.
    /// - Output: no value or a refusal; repeated/stale terminal callbacks cannot overwrite it.
    /// - What: exact same-transaction terminal CAS, keeping unrelated child rows untouched.
    /// - Dependencies: current captured parent and child assignment witness.
    package func settleCapturedGuidedSubagent(_ witness: CapturedGuidedSubagentChildWitness, failed: Bool) throws {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try connection.transaction(.immediate) {
                guard try matchesGuidedChild(witness, on: connection) else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                let row = sessions.filter(sessionId == witness.childID && sessionSubagentStatus == "running")
                let updated = try connection.run(row.update(sessionSubagentStatus <- (failed ? "failed" : "done")))
                guard updated == 1, try matchesGuidedChild(witness, on: connection, status: failed ? "failed" : "done")
                else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            }
        }
    }

    /// - Input: retained connection, fresh unique child message ID and actual text.
    /// - Output: inserted physical rowid.
    /// - What: only an assistant/model-authored complete text message, no generic upsert or human impersonation.
    /// - Dependencies: canonical message records and same-transaction session timestamp.
    private func insertGuidedChildText(on connection: Connection, id: String, childID: String,
                                       text: String, now: Int64) throws -> Int64 {
        let row = try connection.run(messages.insert(messageId <- id, messageSessionId <- childID,
            messageRole <- "assistant", messageContent <- text, messageCreatedAt <- now, messageIsFinished <- true))
        let updated = try connection.run(sessions.filter(sessionId == childID).update(sessionUpdatedAt <- now))
        guard updated == 1 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return row
    }

    /// - Input: exact parent and child/assignment witness, inside a retained SQLite transaction.
    /// - Output: same running physical child only.
    /// - What: recheck parent and child route plus the independent exact assignment row and digest.
    /// - Dependencies: binary owner, stable parent project, current storage.
    private func matchesGuidedChild(_ witness: CapturedGuidedSubagentChildWitness, on connection: Connection,
                                    status: String = "running") throws -> Bool {
        let owner = witness.parent.owner
        guard witness.childRowID > 0, witness.assignmentRowID > 0,
              try matchesGuidedParent(witness.parent, human: witness.parentHuman, on: connection),
              try PassiveVisualHistorySQL.ownsSession(connection, sessionID: witness.childID,
                  projectRoot: owner.storedDirectory, directory: owner.storedDirectory) else { return false }
        let rows = try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT c.rowid,m.rowid,CAST(m.content AS BLOB)
            FROM main.sessions c JOIN main.messages m ON m.session_id=c.id COLLATE BINARY
            WHERE c.id=? COLLATE BINARY AND c.parent_session_id=? COLLATE BINARY
              AND c.project_id=? COLLATE BINARY AND c.directory=? COLLATE BINARY
              AND c.is_archived=0 AND c.subagent_status=? COLLATE BINARY
              AND m.id=? COLLATE BINARY AND m.role='assistant' COLLATE BINARY
              AND m.is_finished=1 AND typeof(m.content)='text'
              AND length(CAST(m.content AS BLOB))=?
            LIMIT 2
            """, witness.childID, owner.sessionID, owner.storedProjectID, owner.storedDirectory,
            status, witness.assignmentID, Int64(witness.assignmentBytes)))
        guard rows.count == 1, let row = rows.first, row.count == 3,
              row[0] as? Int64 == witness.childRowID, row[1] as? Int64 == witness.assignmentRowID,
              let bytes = row[2] as? Blob,
              Data(SHA256.hash(data: Data(bytes.bytes))) == witness.assignmentDigest
        else { return false }
        return localCommandStorageStamp(on: connection, expectedGeneration: witness.parent.storage.generation)
            == witness.parent.storage
    }

    /// - Input: original registry and actual original human display proof, inside the retained transaction.
    /// - Output: same latest persisted human row, text and physical part under that registered parent.
    /// - What: check original human UUID/row/time/part and exact body; no new model-authored request can substitute.
    /// - Dependencies: same-connection parent session and bounded UTF-8 digest.
    private func matchesGuidedParent(_ parent: CapturedRoutedProjectRegistryWitness,
                                     human: CapturedGuidedParentHumanWitness, on connection: Connection) throws -> Bool {
        guard human.owner == parent.owner, human.storage == parent.storage,
              try matchesRoutedRegistry(parent, on: connection) else { return false }
        let rows = try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT m.rowid,m.created_at,CAST(m.content AS BLOB),CAST(p.content AS BLOB)
            FROM main.messages m JOIN main.message_parts p ON p.message_id=m.id COLLATE BINARY
            WHERE m.id=? COLLATE BINARY AND m.session_id=? COLLATE BINARY
              AND m.role='user' COLLATE BINARY AND typeof(m.content)='text'
              AND m.parent_message_id IS NULL AND m.edit_of_message_id IS NULL
              AND length(CAST(m.content AS BLOB))=?
              AND p.id=? COLLATE BINARY AND p.type='text' COLLATE BINARY AND p.sequence_order=0
              AND typeof(p.content)='text' AND length(CAST(p.content AS BLOB))=?
              AND p.tool_name IS NULL AND p.tool_args IS NULL AND p.tool_result IS NULL AND p.tool_call_id IS NULL
              AND NOT EXISTS(SELECT 1 FROM main.messages newer WHERE newer.session_id=m.session_id COLLATE BINARY
                AND newer.role='user' COLLATE BINARY
                AND (newer.created_at>m.created_at OR (newer.created_at=m.created_at AND newer.rowid>m.rowid)))
              AND NOT EXISTS(SELECT 1 FROM main.message_parts extra WHERE extra.message_id=m.id COLLATE BINARY
                AND extra.id<>p.id COLLATE BINARY AND (?=0 OR extra.type<>'compiled_context' COLLATE BINARY))
            LIMIT 2
            """, human.userID, human.owner.sessionID, Int64(human.bodyBytes), human.displayPartID,
            Int64(human.bodyBytes), Int64(human.allowsCompiledContext ? 1 : 0)))
        guard rows.count == 1, let row = rows.first, row.count == 4,
              row[0] as? Int64 == human.rowID, row[1] as? Int64 == human.createdAtSeconds,
              let body = row[2] as? Blob, let display = row[3] as? Blob,
              body.bytes == display.bytes, Data(SHA256.hash(data: Data(body.bytes))) == human.bodyDigest
        else { return false }
        return localCommandStorageStamp(on: connection, expectedGeneration: human.storage.generation) == human.storage
    }
}
