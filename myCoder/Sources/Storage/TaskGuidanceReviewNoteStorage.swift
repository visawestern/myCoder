import Foundation
import SQLite
import MyCoderCore

/// Write-epoch witness bracketing the exact fresh host review observation.
/// A stamp alone is never a verdict or permission; the UI must still validate
/// the retained actual phase and original captured task/plan.
package struct TaskGuidanceReviewPublicationStamp: Equatable, Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    fileprivate let root: Data
    fileprivate let observedWrites: PassiveVisualHistoryReadStamp
}

package struct CommittedTaskGuidanceReviewNote: Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let messageID: String
    package let rowID: Int64
    package let storedCountBeforeAppend: Int
    fileprivate let root: Data
    fileprivate let body: Data
}

extension DatabaseManager {
    /// - Input: original saved owner/stamp and verified context root.
    /// - Output: exact current read epoch of that owner's existing database.
    /// - What: bracket the host's fresh phase/task/terminal/plan review proof; never open or prepare storage.
    /// - Dependencies: retained owner lookup, lifecycle lock and conservative SQLite writes stamp.
    package func captureTaskGuidanceReviewPublication(scope: OrdinaryStoredHistoryScope,
        projectRoot: String?) throws -> TaskGuidanceReviewPublicationStamp {
        let root = projectRoot ?? ChatSession.standaloneProjectKey
        guard (projectRoot == nil) == scope.owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8)
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: TaskGuidanceReviewPublicationStamp?
            try connection.transaction(.deferred) {
                try requireWireStorage(scope.storage, on: connection)
                try ReviewNoteSQL.requireOwner(connection, owner: scope.owner, root: root)
                guard let stamp = try PassiveVisualHistorySQL.readStamp(connection)
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                result = .init(owner: scope.owner, storage: scope.storage, root: Data(root.utf8), observedWrites: stamp)
            }
            guard let result, try PassiveVisualHistorySQL.readStamp(connection) == result.observedWrites
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try requireWireStorage(scope.storage, on: connection)
            return result
        }
    }

    /// - Input: actual committed note and original body projected to its feed.
    /// - Output: true only while the original owner and this exact newest row remain current.
    /// - What: check after synchronous observable feed notification; no second write or stale display append.
    /// - Dependencies: exact connection, scope and latest physical note row.
    package func isCommittedTaskGuidanceReviewNoteCurrent(_ receipt: CommittedTaskGuidanceReviewNote,
                                                         body: String) throws -> Bool {
        guard Data(body.utf8) == receipt.body else { return false }
        return try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            try connection.transaction(.deferred) {
                try requireWireStorage(receipt.storage, on: connection)
                try ReviewNoteSQL.requireOwner(connection, owner: receipt.owner, root: String(decoding: receipt.root, as: UTF8.self))
                let row = try connection.prepare("""
                    SELECT rowid,id=? COLLATE BINARY,role='system',CAST(content AS BLOB)=?,
                      is_finished,is_streaming
                    FROM main.messages WHERE session_id=? COLLATE BINARY ORDER BY created_at DESC,rowid DESC LIMIT 1
                    """, receipt.messageID, Blob(bytes: Array(receipt.body)), receipt.owner.sessionID).failableNext()
                current = row?.count == 6 && row?[0] as? Int64 == receipt.rowID && row?[1] as? Int64 == 1
                    && row?[2] as? Int64 == 1 && row?[3] as? Int64 == 1 && row?[4] as? Int64 == 1 && row?[5] as? Int64 == 0
            }
            try requireWireStorage(receipt.storage, on: connection)
            return current
        }
    }
}

extension DatabaseBridge {
    /// - Input: same write stamp before and after full exact host proof, original pair and actual generated system note.
    /// - Output: one freshly committed note receipt or complete rollback on any intervening write/owner mismatch.
    /// - What: compare the full proof's unchanged write epoch and current raw pair inside the actual note INSERT
    ///   transaction; never generic upsert, duplicate user row, model call or review continuation.
    /// - Dependencies: retained lifecycle lock, SQLite immediate transaction and exact completed pair.
    package func commitTaskGuidanceReviewNote(stamp: TaskGuidanceReviewPublicationStamp,
        humanID: String, humanText: String, assistantID: String, answer: String, noteID: String, note: String)
        throws -> CommittedTaskGuidanceReviewNote {
        try Task.checkCancellation()
        guard [humanID, assistantID, noteID].allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) && $0.utf8.count <= 4096 }),
              Set([humanID, assistantID, noteID].map { Data($0.utf8) }).count == 3,
              !humanText.isEmpty, !answer.isEmpty, !note.isEmpty, note.utf8.count <= 65_536
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return try db.lifecycleLock.withLock {
            guard let connection = db.db else { throw DatabaseError.notInitialized }
            var receipt: CommittedTaskGuidanceReviewNote?
            try connection.transaction(.immediate) {
                try db.requireWireStorage(stamp.storage, on: connection)
                try ReviewNoteSQL.requireOwner(connection, owner: stamp.owner, root: String(decoding: stamp.root, as: UTF8.self))
                guard try PassiveVisualHistorySQL.readStamp(connection) == stamp.observedWrites
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                try ReviewNoteSQL.requireCompletedPair(connection, owner: stamp.owner,
                    humanID: humanID, humanText: humanText, assistantID: assistantID, answer: answer)
                try Task.checkCancellation()
                let inserted = try ReviewNoteSQL.insertNewNote(connection, owner: stamp.owner, noteID: noteID, body: note)
                try db.requireWireStorage(stamp.storage, on: connection)
                try Task.checkCancellation()
                receipt = .init(owner: stamp.owner, storage: stamp.storage, messageID: noteID, rowID: inserted.rowID,
                    storedCountBeforeAppend: inserted.priorCount, root: stamp.root, body: Data(note.utf8))
            }
            guard let receipt else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return receipt
        }
    }
}

private enum ReviewNoteSQL {
    /// - Input: captured raw owner/root and current transaction.
    /// - Output: no value or exact ownership refusal.
    /// - What: never resolve another workspace or open a cold project database.
    /// - Dependencies: exact session record and existing registry/route read.
    static func requireOwner(_ connection: Connection, owner: OrdinaryStoredHistoryOwner, root: String) throws {
        guard try connection.scalar("""
            SELECT 1 FROM main.sessions WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY
              AND directory=? COLLATE BINARY AND typeof(id)='text' AND typeof(project_id)='text'
              AND typeof(directory)='text' AND typeof(is_archived)='integer' AND is_archived=0
              AND parent_session_id IS NULL AND subagent_status IS NULL
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory) as? Int64 == 1,
              try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID,
                projectRoot: root, directory: owner.storedDirectory) else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
        if !owner.storedProjectID.utf8.elementsEqual(ChatSession.standaloneProjectKey.utf8) {
            guard try connection.scalar("""
                SELECT 1 FROM main.projects WHERE id=? COLLATE BINARY AND path=? COLLATE BINARY
                  AND typeof(id)='text' AND typeof(path)='text' AND archived_at IS NULL
                """, owner.storedProjectID, root) as? Int64 == 1
            else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
        }
    }

    /// - Input: retained original request, actual terminal answer and same unchanged write epoch.
    /// - Output: exact latest authored/assistant pair or refusal.
    /// - What: reject a newer human/assistant or nonterminal streaming body without materializing arbitrary history.
    ///   The bracketed typed host proof already validates physical authored IDs, report, tools and applicable plan.
    /// - Dependencies: recent BINARY row order and exact body bytes.
    static func requireCompletedPair(_ connection: Connection, owner: OrdinaryStoredHistoryOwner,
        humanID: String, humanText: String, assistantID: String, answer: String) throws {
        let query = try connection.prepare("""
            SELECT role,CASE WHEN role='assistant' COLLATE BINARY THEN
                id=? COLLATE BINARY AND typeof(content)='text' AND CAST(content AS BLOB)=?
              ELSE id=? COLLATE BINARY AND typeof(content)='text' AND CAST(content AS BLOB)=? END,
              is_finished,is_streaming
            FROM main.messages WHERE session_id=? COLLATE BINARY AND role IN ('user','assistant')
            ORDER BY created_at DESC,rowid DESC LIMIT 2
            """, assistantID, Blob(bytes: Array(answer.utf8)), humanID, Blob(bytes: Array(humanText.utf8)), owner.sessionID)
        guard let assistant = try query.failableNext(), assistant.count == 4, assistant[0] as? String == "assistant",
              assistant[1] as? Int64 == 1, assistant[2] as? Int64 == 1, assistant[3] as? Int64 == 0,
              let human = try query.failableNext(), human.count == 4, human[0] as? String == "user",
              human[1] as? Int64 == 1, human[3] as? Int64 == 0, try query.failableNext() == nil
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
    }

    /// - Input: exact owner, unique generated note ID and actual verdict text.
    /// - Output: fresh physical note row and pre-insert count for feed publication.
    /// - What: one INSERT, no existing row replacement; preserve chronological suffix and session update.
    /// - Dependencies: captured connection, indexed count/ID probes and transaction rollback.
    static func insertNewNote(_ connection: Connection, owner: OrdinaryStoredHistoryOwner, noteID: String, body: String)
        throws -> (rowID: Int64, priorCount: Int) {
        guard try connection.scalar("SELECT 1 FROM main.messages WHERE id=? COLLATE BINARY LIMIT 1", noteID) == nil,
              try connection.scalar("SELECT 1 FROM main.message_parts WHERE message_id=? COLLATE BINARY LIMIT 1", noteID) == nil,
              let count = try connection.scalar("SELECT count(*) FROM main.messages WHERE session_id=? COLLATE BINARY",
                owner.sessionID) as? Int64, let index = Int(exactly: count), index >= 2,
              let latest = try connection.scalar("SELECT max(created_at) FROM main.messages WHERE session_id=? COLLATE BINARY",
                owner.sessionID) as? Int64 else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let now = max(latest, Int64(Date().timeIntervalSince1970))
        try connection.run("""
            INSERT INTO main.messages(id,session_id,role,content,created_at,is_finished,is_streaming)
            VALUES(?,?,'system',CAST(? AS TEXT),?,1,0)
            """, noteID, owner.sessionID, Blob(bytes: Array(body.utf8)), now)
        guard connection.changes == 1,
              let row = try connection.scalar("SELECT rowid FROM main.messages WHERE id=? COLLATE BINARY", noteID) as? Int64
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        try connection.run("""
            UPDATE main.sessions SET updated_at=? WHERE id=? COLLATE BINARY
              AND project_id=? COLLATE BINARY AND directory=? COLLATE BINARY
            """, now, owner.sessionID, owner.storedProjectID, owner.storedDirectory)
        guard connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return (row, index)
    }
}
