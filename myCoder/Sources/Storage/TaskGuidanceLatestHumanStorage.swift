import Foundation
import CryptoKit
import SQLite
import Synchronization
import MyCoderCore

/// Exact bounded observation of the newest physical human row before the
/// host starts an assistant attempt. Not a commit, phase, durable incarnation
/// or action-authority receipt.
package struct TaskGuidanceStoredHumanObservation: Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let rowID: Int64
    package let createdAtSeconds: Int64
    package let record: MessageRecord
    package let parts: [MessagePartRecord]

    init(owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp,
                     rowID: Int64, createdAtSeconds: Int64, record: MessageRecord,
                     parts: [MessagePartRecord]) {
        self.owner = owner
        self.storage = storage
        self.rowID = rowID
        self.createdAtSeconds = createdAtSeconds
        self.record = record
        self.parts = parts
    }
}

extension DatabaseManager {
    /// - Input: exact captured chat scope and newest authored human's ID/body.
    /// - Output: at most one preceding same-chat human body, or nil when absent/unbound.
    /// - What: read only the immediately preceding authored user request, never a visible feed,
    ///   unrelated chat, tool result, assistant content or action authorization.
    /// - Dependencies: lifecycleLock, exact latest-human SQL, prepared storage stamp.
    package func readPreviousTaskGuidanceHuman(scope: OrdinaryStoredHistoryScope?, currentUserID: String?,
                                                currentPrompt: String) throws -> String? {
        guard let scope, let currentUserID else { return nil }
        try Task.checkCancellation()
        let expectation = TaskGuidanceHumanExpectation.exact(currentPrompt)
        try TaskGuidanceHumanSQL.validate(owner: scope.owner, userID: currentUserID, expectation: expectation)
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var prior: String?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                try TaskGuidanceHumanSQL.requireOwner(scope.owner, connection: connection)
                let current = try TaskGuidanceHumanSQL.latest(owner: scope.owner, userID: currentUserID,
                    expectation: expectation, connection: connection)
                let rows = try connection.prepare("""
                    SELECT CASE WHEN length(CAST(content AS BLOB)) <= ? THEN CAST(content AS BLOB) END,
                           typeof(content), typeof(session_id), typeof(role)
                    FROM messages WHERE session_id = ? COLLATE BINARY AND role = 'user' COLLATE BINARY
                        AND (created_at < ? OR (created_at = ? AND rowid < ?))
                    ORDER BY created_at DESC, rowid DESC LIMIT 1
                    """, TaskGuidanceHumanSQL.textLimit, scope.owner.sessionID, current.createdAtSeconds,
                    current.createdAtSeconds, current.rowID)
                if let row = try rows.failableNext() {
                    guard row.count == 4, row[1] as? String == "text", row[2] as? String == "text",
                          row[3] as? String == "text", let blob = row[0] as? Blob,
                          let text = String(bytes: blob.bytes, encoding: .utf8),
                          text.utf8.elementsEqual(blob.bytes), try rows.failableNext() == nil
                    else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                    prior = text
                }
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try Task.checkCancellation()
            return prior
        }
    }

    /// - Input: captured exact owner/schema, preassigned user ID and original authored bytes.
    /// - Output: newest saved text-only human row and its exact ordered text part, or explicit denial.
    /// - What: one coherent bounded read; no backward user search, history hydration or turn authority.
    /// - Dependencies: lifecycleLock, localCommandStorageStamp, TaskGuidanceHumanSQL.
    package func readTaskGuidanceLatestHuman(owner: OrdinaryStoredHistoryOwner,
                                             expectedStorage: LocalCommandStorageStamp,
                                             userID: String, rawAuthoredText: String) throws -> TaskGuidanceStoredHumanObservation {
        try readTaskGuidanceLatestHuman(owner: owner, expectedStorage: expectedStorage, userID: userID,
            expectation: .exact(rawAuthoredText))
    }

    /// - Input: exact retained owner/schema, user ID and original authored SHA-256.
    /// - Output: same bounded observation if actual raw body and exact initial text mirror agree.
    /// - What: manual display-time recheck without retaining raw prompt in the metadata capture.
    /// - Dependencies: identical physical newest-human query and exact UTF-8 digest.
    package func readTaskGuidanceLatestHuman(owner: OrdinaryStoredHistoryOwner,
                                             expectedStorage: LocalCommandStorageStamp,
                                             userID: String, authoredPromptSHA256: String) throws -> TaskGuidanceStoredHumanObservation {
        try readTaskGuidanceLatestHuman(owner: owner, expectedStorage: expectedStorage, userID: userID,
            expectation: .digest(authoredPromptSHA256))
    }

    /// - Input: exact current project/chat, generation and original authored human.
    /// - Output: physical newest saved human for this owner, or denial.
    /// - What: verify the persisted project registry and route in the same SQL read, including the first request.
    /// - Dependencies: LocalCommandStorageStamp and bounded latest-human SQL.
    package func readPointEditorialLatestHuman(scope: PassiveRecordedFileJournalScope,
        expectedGeneration: DatabaseStartupReadReceipt, userID: String, rawAuthoredText: String)
        throws -> TaskGuidanceStoredHumanObservation {
        guard let stamp = localCommandStorageStamp(expectedGeneration: expectedGeneration) else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }
        let owner = OrdinaryStoredHistoryOwner(sessionID: scope.sessionID, storedProjectID: scope.projectRoot,
                                                storedDirectory: scope.projectRoot)
        return try readTaskGuidanceLatestHuman(owner: owner, expectedStorage: stamp, userID: userID,
            expectation: .exact(rawAuthoredText), exactProjectRoot: scope.projectRoot)
    }

    /// - Input: exact saved scope and one validated authored-text witness.
    /// - Output: coherent newest physical human observation.
    /// - What: shared bounded read, no additional query in the existing send path.
    /// - Dependencies: lifecycleLock, TaskGuidanceHumanSQL, exact expectation.
    private func readTaskGuidanceLatestHuman(owner: OrdinaryStoredHistoryOwner,
                                             expectedStorage: LocalCommandStorageStamp, userID: String,
                                             expectation: TaskGuidanceHumanExpectation,
                                             exactProjectRoot: String? = nil) throws -> TaskGuidanceStoredHumanObservation {
        try Task.checkCancellation()
        try TaskGuidanceHumanSQL.validate(owner: owner, userID: userID, expectation: expectation)
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var observed: TaskGuidanceStoredHumanObservation?
            var editorialStamp: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                try TaskGuidanceHumanSQL.requireOwner(owner, connection: connection)
                if let exactProjectRoot {
                    guard try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID,
                        projectRoot: exactProjectRoot, directory: owner.storedDirectory),
                        let stamp = try PassiveVisualHistorySQL.readStamp(connection) else {
                        throw OrdinaryStoredHistoryReadError.ownerNotFound
                    }
                    editorialStamp = stamp
                }
                let row = try TaskGuidanceHumanSQL.latest(owner: owner, userID: userID,
                    expectation: expectation, connection: connection)
                let parts = try TaskGuidanceHumanSQL.textParts(userID: userID, rawText: row.record.content,
                    connection: connection)
                observed = .init(owner: owner, storage: expectedStorage, rowID: row.rowID,
                    createdAtSeconds: row.createdAtSeconds, record: row.record, parts: parts)
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            if exactProjectRoot != nil {
                guard let editorialStamp, try PassiveVisualHistorySQL.readStamp(connection) == editorialStamp else {
                    throw OrdinaryStoredHistoryReadError.storageChanged
                }
            }
            try Task.checkCancellation()
            guard let observed else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return observed
        }
    }
}

private final class TaskGuidanceHumanReadCancellation: Sendable {
    let flag = Mutex(false)
}

extension DatabaseBridge {
    /// - Input: existing captured scope, exact current user ID and authored text.
    /// - Output: the preceding same-session human's body only.
    /// - What: run the bounded read off the UI actor; no fallback when the scope is unavailable.
    /// - Dependencies: DatabaseManager queue and exact storage receipt.
    package func preparePreviousTaskGuidanceHuman(scope: OrdinaryStoredHistoryScope?, currentUserID: String?,
                                                   currentPrompt: String) async throws -> String? {
        guard let scope, let currentUserID else { return nil }
        try Task.checkCancellation()
        let manager = db
        let result: String? = try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    continuation.resume(returning: try manager.readPreviousTaskGuidanceHuman(scope: scope,
                        currentUserID: currentUserID, currentPrompt: currentPrompt))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        try Task.checkCancellation()
        guard manager.localCommandStorageStamp(expectedGeneration: scope.storage.generation) == scope.storage
        else { throw OrdinaryStoredHistoryReadError.storageChanged }
        return result
    }

    /// - Input: retained exact owner/storage and original human ID/text.
    /// - Output: bounded local observation or cancellation/storage denial.
    /// - What: off-actor read on the storage queue; cancellation never yields an empty or stale observation.
    /// - Dependencies: DatabaseManager queue, checked continuation and cancellation flag.
    package func prepareTaskGuidanceLatestHuman(owner: OrdinaryStoredHistoryOwner,
                                                expectedStorage: LocalCommandStorageStamp,
                                                userID: String, rawAuthoredText: String) async throws -> TaskGuidanceStoredHumanObservation {
        try Task.checkCancellation()
        let manager = db
        let cancellation = TaskGuidanceHumanReadCancellation()
        let result: TaskGuidanceStoredHumanObservation = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                manager.queue.async {
                    guard !cancellation.flag.withLock({ $0 }) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        let value = try manager.readTaskGuidanceLatestHuman(owner: owner,
                            expectedStorage: expectedStorage, userID: userID, rawAuthoredText: rawAuthoredText)
                        continuation.resume(returning: value)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellation.flag.withLock { $0 = true }
        }
        try Task.checkCancellation()
        guard manager.localCommandStorageStamp(expectedGeneration: expectedStorage.generation) == expectedStorage
        else { throw OrdinaryStoredHistoryReadError.storageChanged }
        return result
    }
}

/// Either original literal bytes or an independently captured authored digest.
enum TaskGuidanceHumanExpectation {
    case exact(String)
    case digest(String)

    /// - Input: witness supplied by the caller and agreed resource ceiling.
    /// - Output: whether the exact raw/digest witness is well formed.
    /// - What: no normalization or guessing.
    /// - Dependencies: UTF-8 and canonical lowercase SHA-256 label.
    func valid(textLimit: Int64) -> Bool {
        switch self {
        case .exact(let raw):
            return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && raw.utf8.count <= Int(textLimit)
        case .digest(let digest):
            return digest.utf8.count == 64 && digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    /// - Input: actual bounded physical row body.
    /// - Output: exact byte/digest match, never a guessed or empty human request.
    /// - What: hash actual UTF-8 when reobserving a digest-only manual receipt.
    /// - Dependencies: CryptoKit and exact UTF-8.
    func matches(_ body: String) -> Bool {
        switch self {
        case .exact(let raw): return body.utf8.elementsEqual(raw.utf8)
        case .digest(let expected):
            guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let actual = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
            return actual == expected
        }
    }
}

enum TaskGuidanceHumanSQL {
    static let identityLimit: Int64 = 4_096
    static let textLimit: Int64 = 65_536
    static let metadataLimit: Int64 = 65_536

    struct Latest {
        let rowID: Int64
        let createdAtSeconds: Int64
        let record: MessageRecord
    }

    /// - Input: captured exact owner, human ID and original prompt.
    /// - Output: no value, or explicit invalid owner/record error.
    /// - What: reject unusable or oversized observations instead of truncating or guessing a row.
    /// - Dependencies: UTF-8 byte limits retained in SQL projections.
    static func validate(owner: OrdinaryStoredHistoryOwner, userID: String, expectation: TaskGuidanceHumanExpectation) throws {
        let identities = [owner.sessionID, owner.storedProjectID, owner.storedDirectory, userID]
        guard !owner.sessionID.isEmpty, !owner.storedProjectID.isEmpty, !userID.isEmpty,
              identities.allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= Int(identityLimit) }) else {
            throw OrdinaryStoredHistoryReadError.invalidOwner
        }
        guard expectation.valid(textLimit: textLimit) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
    }

    /// - Input: retained exact saved session/project/directory and prepared connection.
    /// - Output: no value or explicit missing owner error.
    /// - What: exact SQLite BINARY owner match with text types; no workspace alias/fallback.
    /// - Dependencies: existing sessions identity index.
    static func requireOwner(_ owner: OrdinaryStoredHistoryOwner, connection: Connection) throws {
        let query = try connection.prepare("""
            SELECT 1 FROM sessions WHERE id = ? COLLATE BINARY
              AND project_id = ? COLLATE BINARY AND directory = ? COLLATE BINARY
              AND typeof(id) = 'text' AND typeof(project_id) = 'text' AND typeof(directory) = 'text'
            LIMIT 2
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory)
        guard let row = try query.failableNext(), row.count == 1, row[0] as? Int64 == 1,
              try query.failableNext() == nil else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
    }

    // LIMIT the physical chronological rows before checking role. CASE avoids
    // materializing later assistant content or oversized data. Type/NULL flags
    // are checked after selection, never filtered out of history.
    private static let latestSQL = """
        SELECT rowid, created_at,
               CASE WHEN length(CAST(id AS BLOB)) <= ? THEN CAST(id AS BLOB) END,
               CASE WHEN length(CAST(session_id AS BLOB)) <= ? THEN CAST(session_id AS BLOB) END,
               CASE WHEN length(CAST(role AS BLOB)) <= 32 THEN CAST(role AS BLOB) END,
               CASE WHEN role = 'user' COLLATE BINARY THEN
                   CASE WHEN length(CAST(content AS BLOB)) <= ? THEN CAST(content AS BLOB) END END,
               is_finished,
               CASE WHEN role = 'user' COLLATE BINARY THEN
                   CASE WHEN length(CAST(metadata AS BLOB)) <= ? THEN CAST(metadata AS BLOB) END END,
               metadata IS NULL,
               typeof(id) = 'text' AND typeof(session_id) = 'text'
                   AND typeof(role) = 'text' AND typeof(content) = 'text'
                   AND (metadata IS NULL OR typeof(metadata) = 'text'),
               reasoning IS NULL AND model_id IS NULL AND provider_id IS NULL
                   AND prompt_tokens IS NULL AND completion_tokens IS NULL AND cost_usd IS NULL
                   AND typeof(is_streaming) = 'integer' AND is_streaming = 0
        FROM messages WHERE session_id = ? COLLATE BINARY
        ORDER BY created_at DESC, rowid DESC LIMIT 1
        """

    /// - Input: exact owned chat, expected human ID/raw text and same connection.
    /// - Output: one selected raw human row or explicit invalid record.
    /// - What: prove newest physical role/identity/bytes and preserve actual unfinished flag without loading history.
    /// - Dependencies: latestSQL and exact BLOB decoding.
    static func latest(owner: OrdinaryStoredHistoryOwner, userID: String, expectation: TaskGuidanceHumanExpectation,
                       connection: Connection) throws -> Latest {
        let rows = try connection.prepare(latestSQL, identityLimit, identityLimit, textLimit,
                                          metadataLimit, owner.sessionID)
        guard let row = try rows.failableNext(), row.count == 11,
              let rowID = row[0] as? Int64, rowID > 0, let created = row[1] as? Int64,
              let finished = row[6] as? Int64, finished == 0 || finished == 1,
              row[9] as? Int64 == 1, row[10] as? Int64 == 1,
              try identifier(row[2]).utf8.elementsEqual(userID.utf8),
              try identifier(row[3]).utf8.elementsEqual(owner.sessionID.utf8),
              try text(row[4]) == "user", try rows.failableNext() == nil
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let body = try text(row[5])
        guard expectation.matches(body) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let metadata = try cleanMetadata(row[7], nullFlag: row[8])
        let record = MessageRecord(id: userID, sessionId: owner.sessionID, role: "user", content: body,
            createdAt: Date(timeIntervalSince1970: TimeInterval(created)), isFinished: finished == 1, metadata: metadata)
        return .init(rowID: rowID, createdAtSeconds: created, record: record)
    }

    // Only actual initial display text. No image/tool value is projected.
    // LIMIT 2 exposes any extra part so it cannot disappear by truncation.
    private static let partsSQL = """
        SELECT CASE WHEN length(CAST(id AS BLOB)) <= ? THEN CAST(id AS BLOB) END,
               CASE WHEN length(CAST(message_id AS BLOB)) <= ? THEN CAST(message_id AS BLOB) END,
               CASE WHEN length(CAST(type AS BLOB)) <= 32 THEN CAST(type AS BLOB) END,
               CASE WHEN type = 'text' COLLATE BINARY THEN
                   CASE WHEN length(CAST(content AS BLOB)) <= ? THEN CAST(content AS BLOB) END END,
               sequence_order,
               typeof(id) = 'text' AND typeof(message_id) = 'text' AND typeof(type) = 'text' AND typeof(content) = 'text',
               tool_name IS NULL AND tool_args IS NULL AND tool_result IS NULL AND tool_call_id IS NULL
        FROM message_parts WHERE message_id = ? COLLATE BINARY
        ORDER BY sequence_order, rowid LIMIT 2
        """

    /// - Input: exact newest human ID and authored text in the same transaction.
    /// - Output: actual ordered text display part or explicit invalid record.
    /// - What: nonempty UI text emits one exact text part at order zero; reject missing, extra or opaque parts.
    /// - Dependencies: partsSQL, identifiers and nil-vs-empty tool-field checks.
    static func textParts(userID: String, rawText: String, connection: Connection) throws -> [MessagePartRecord] {
        let rows = try connection.prepare(partsSQL, identityLimit, identityLimit, textLimit, userID)
        guard let first = try rows.failableNext(), first.count == 7,
              first[4] as? Int64 == 0, first[5] as? Int64 == 1, first[6] as? Int64 == 1,
              try identifier(first[1]).utf8.elementsEqual(userID.utf8), try text(first[2]) == "text",
              try rows.failableNext() == nil else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let partID = try identifier(first[0])
        let body = try text(first[3])
        guard body.utf8.elementsEqual(rawText.utf8) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return [.init(id: partID, messageId: userID, type: "text", content: body, sequenceOrder: 0)]
    }

    /// - Input: optional bounded raw metadata and SQL NULL witness.
    /// - Output: exact metadata or nil; malformed/oversized or known noninitial metadata is denied.
    /// - What: retain bytes without interpreting arbitrary metadata as authorship or action authority.
    /// - Dependencies: JSONValue typed object decoding, MessageMetadataCodec interruption fields.
    private static func cleanMetadata(_ cell: Binding?, nullFlag: Binding?) throws -> String? {
        if nullFlag as? Int64 == 1 {
            guard cell == nil else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return nil
        }
        guard nullFlag as? Int64 == 0 else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let raw = try text(cell)
        let value: JSONValue
        do {
            value = try JSONValue.decode(Data(raw.utf8))
        } catch {
            throw OrdinaryStoredHistoryReadError.invalidRecord
        }
        guard let object = value.objectValue,
              object["wasInterrupted"] == nil || object["wasInterrupted"] == .bool(false),
              object["metadataBeforeInterruption"] == nil,
              object["recordedLocalPreparationAttempts"] == nil,
              object["contextSummary"] == nil else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return raw
    }

    /// - Input: SQLite BLOB returned by a bounded projection.
    /// - Output: exact UTF-8 including an actual authored NUL, or denial.
    /// - What: no C-string truncation, normalization or lossy repair.
    /// - Dependencies: SQLite.Blob and Foundation UTF-8.
    private static func text(_ cell: Binding?) throws -> String {
        guard let blob = cell as? Blob, let value = String(bytes: blob.bytes, encoding: .utf8),
              value.utf8.elementsEqual(blob.bytes) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return value
    }

    /// - Input: one bounded BLOB identifier.
    /// - Output: exact nonempty NUL-free UTF-8 or denial.
    /// - What: identity is never normalized or guessed.
    /// - Dependencies: text.
    private static func identifier(_ cell: Binding?) throws -> String {
        let value = try text(cell)
        guard !value.isEmpty, !value.utf8.contains(0) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return value
    }
}
