import Foundation
import SQLite
import MyCoderCore

/// Exact bounded point request after the compiler and the host assistant shell.
package struct TaskGuidancePointStoredObservation: Sendable, Equatable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let humanRowID: Int64
    package let humanCreated: Int64
    package let humanTextPartID: Data
    package let assistantRowID: Int64
    package let assistantCreated: Int64
    fileprivate let suffixIdentity: String
}

/// Already produced compiler data, never a command or provider cache receipt.
package struct TaskGuidancePointExpected: Sendable {
    package let request: PointRequestSnapshot
    package let rawPrompt: String
    package let compiledContext: String?
    package let contextSummary: String
    package let knownNoticeID: String?
    package let knownNoticeBody: String?
    package let assistantReport: ContextAssemblyReport?

    package init(request: PointRequestSnapshot, rawPrompt: String, compiledContext: String?,
                 contextSummary: String, knownNotice: Message?, assistantReport: ContextAssemblyReport?) {
        self.request = request
        self.rawPrompt = rawPrompt
        self.compiledContext = compiledContext
        self.contextSummary = contextSummary
        knownNoticeID = knownNotice?.id
        knownNoticeBody = knownNotice?.content
        self.assistantReport = assistantReport
    }
}

extension DatabaseManager {
    /// - Input: exact saved owner/stamp and the actual compiler/visible-shell evidence.
    /// - Output: bounded physical identities only if the persisted suffix is exact.
    /// - What: read only the newest two/three rows and their expected parts, not historical content.
    /// - Dependencies: SQLite deferred read, typed PointRequestSnapshot and ContextAssemblyReport.
    package func readTaskGuidancePointStored(owner: OrdinaryStoredHistoryOwner, expectedStorage: LocalCommandStorageStamp,
                                             expected: TaskGuidancePointExpected) throws -> TaskGuidancePointStoredObservation {
        try Task.checkCancellation()
        let marker = ChatSession.standaloneProjectKey
        let root = owner.storedDirectory == marker ? "" : owner.storedDirectory
        let ids = [owner.sessionID, owner.storedProjectID, owner.storedDirectory, expected.request.userID,
                   expected.request.assistantID, expected.request.requestID] + [expected.knownNoticeID].compactMap { $0 }
        guard owner.storedProjectID.utf8.elementsEqual(owner.storedDirectory.utf8),
              ids.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) && $0.utf8.count <= 4096 }),
              expected.rawPrompt.utf8.count <= 65_536,
              expected.request.belongs(to: owner.sessionID, projectRoot: root,
                    userID: expected.request.userID, prompt: expected.rawPrompt),
              (expected.knownNoticeID == nil) == (expected.knownNoticeBody == nil)
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: TaskGuidancePointStoredObservation?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                guard try PointGuidanceStoredSQL.ownerMatches(connection, owner: owner)
                else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
                result = try PointGuidanceStoredSQL.observe(connection, owner: owner, storage: expectedStorage, expected: expected)
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try Task.checkCancellation()
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return result
        }
    }
}

extension DatabaseManager {
    /// - Input: the original exact stored shell and actual generated context expectation.
    /// - Output: one terminal local failure committed, or no mutation on mismatch.
    /// - What: read and compare the same bounded suffix in a write transaction before updating
    ///   just the empty assistant body and its terminal flag. No generic upsert/parts rewrite.
    /// - Dependencies: original storage stamp, SQLite lifecycleLock, actual row identifiers.
    package func retireTaskGuidancePointUnsent(_ captured: TaskGuidancePointStoredObservation,
                                               expected: TaskGuidancePointExpected, reason: String) throws {
        guard !reason.isEmpty, reason.utf8.count <= 65_536, !reason.utf8.contains(0)
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let owner = captured.owner
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            try connection.transaction(.immediate) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: captured.storage.generation) == captured.storage,
                      try PointGuidanceStoredSQL.ownerMatches(connection, owner: owner)
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                guard try PointGuidanceStoredSQL.observe(connection, owner: owner,
                    storage: captured.storage, expected: expected) == captured
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                try connection.run("""
                  UPDATE main.messages SET content=?,is_finished=1,is_streaming=0
                  WHERE rowid=? AND created_at=? AND id=? COLLATE BINARY AND session_id=? COLLATE BINARY
                    AND role='assistant' COLLATE BINARY AND content='' AND is_finished=0 AND is_streaming=0
                    AND parent_message_id IS NULL AND edit_of_message_id IS NULL
                  """, reason, captured.assistantRowID, captured.assistantCreated, expected.request.assistantID,
                       owner.sessionID)
                guard connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            }
        }
    }
}

private enum PointGuidanceStoredSQL {
    /// - Input: exact captured session/project identity and the same prepared connection.
    /// - Output: true only if persisted session, project registry and optional route still agree.
    /// - What: reuse the existing read-only visual owner proof; standalone retains its exact sentinel.
    /// - Dependencies: PassiveVisualHistorySQL and one exact BINARY session lookup.
    static func ownerMatches(_ db: Connection, owner: OrdinaryStoredHistoryOwner) throws -> Bool {
        guard try db.scalar("""
            SELECT 1 FROM main.sessions WHERE id=? COLLATE BINARY AND project_id=? COLLATE BINARY
              AND directory=? COLLATE BINARY AND typeof(id)='text' AND typeof(project_id)='text' AND typeof(directory)='text'
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory) as? Int64 == 1
        else { return false }
        return try PassiveVisualHistorySQL.ownsSession(db, sessionID: owner.sessionID,
            projectRoot: owner.storedDirectory, directory: owner.storedDirectory)
    }

    private struct Row {
        let rowID: Int64
        let created: Int64
        let id: String
        let role: String
        let body: String
        let finished: Bool
        let metadata: String?
    }

    /// - Input: a bounded typed snapshot or identity.
    /// - Output: stable sorted-key encoded bytes.
    /// - What: compare typed values independently of JSON field order.
    /// - Dependencies: JSONEncoder.
    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    /// - Input: an exact bounded SQLite suffix row projection.
    /// - Output: typed physical identity and message body/metadata, or refusal.
    /// - What: decode only the required fields and reject interrupted or malformed rows.
    /// - Dependencies: strictPointTaskText and JSONValue.
    private static func readRow(_ row: [Binding?]) throws -> Row {
        guard row.count == 10, row[8] as? Int64 == 1, row[9] as? Int64 == 1,
              let rowID = row[0] as? Int64, rowID > 0, let created = row[1] as? Int64,
              let id = DatabaseManager.strictPointTaskText(row[2]), let role = DatabaseManager.strictPointTaskText(row[3]),
              let body = DatabaseManager.strictPointTaskText(row[4]), let finished = row[5] as? Int64,
              finished == 0 || finished == 1, let isNull = row[7] as? Int64,
              isNull == 0 || isNull == 1 else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let metadata = DatabaseManager.strictPointTaskText(row[6])
        guard (metadata == nil) == (isNull == 1) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        if let metadata {
            let decoded = try JSONValue.decode(Data(metadata.utf8))
            guard let object = decoded.objectValue, object["metadataBeforeInterruption"] == nil,
                  object["wasInterrupted"] == nil || object["wasInterrupted"] == .bool(false)
            else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        }
        return .init(rowID: rowID, created: created, id: id, role: role, body: body,
                     finished: finished == 1, metadata: metadata)
    }

    /// - Input: exact latest suffix inside the already checked transaction.
    /// - Output: physical human/text and assistant locators.
    /// - What: compare the typed stored request, compiler body and known host notice/assistant report.
    /// - Dependencies: ordered LIMIT and bounded part projections.
    static func observe(_ db: Connection, owner: OrdinaryStoredHistoryOwner, storage: LocalCommandStorageStamp,
                        expected: TaskGuidancePointExpected) throws -> TaskGuidancePointStoredObservation {
        let count: Int64 = expected.knownNoticeID == nil ? 2 : 3
        let query = try db.prepare("""
          SELECT rowid,created_at,CASE WHEN length(CAST(id AS BLOB))<=4096 THEN CAST(id AS BLOB) END,
            CASE WHEN length(CAST(role AS BLOB))<=32 THEN CAST(role AS BLOB) END,
            CASE WHEN length(CAST(content AS BLOB))<=262144 THEN CAST(content AS BLOB) END,is_finished,
            CASE WHEN length(CAST(metadata AS BLOB))<=262144 THEN CAST(metadata AS BLOB) END,metadata IS NULL,
            typeof(id)='text' AND typeof(role)='text' AND typeof(content)='text'
              AND (metadata IS NULL OR typeof(metadata)='text'),
            reasoning IS NULL AND model_id IS NULL AND provider_id IS NULL AND prompt_tokens IS NULL
              AND completion_tokens IS NULL AND cost_usd IS NULL
              AND typeof(is_streaming)='integer' AND is_streaming=0
              AND parent_message_id IS NULL AND edit_of_message_id IS NULL
          FROM main.messages WHERE session_id=? COLLATE BINARY
          ORDER BY created_at DESC,rowid DESC LIMIT ?
          """, owner.sessionID, count)
        var rows: [Row] = []
        while let row = try query.failableNext() { rows.append(try readRow(row)) }
        guard rows.count == Int(count), let shell = rows.first, let human = rows.last,
              shell.id.utf8.elementsEqual(expected.request.assistantID.utf8), shell.role == "assistant",
              shell.body.isEmpty, !shell.finished,
              human.id.utf8.elementsEqual(expected.request.userID.utf8), human.role == "user",
              human.body.utf8.elementsEqual(expected.rawPrompt.utf8),
              let info = MessageMetadataCodec.decode(human.metadata).sendInfo,
              let saved = info.pointRequest, let collection = info.recordedContextCollection,
              collection.modeRaw.utf8.elementsEqual(expected.request.mode.rawValue.utf8),
              collection.observedAt == expected.request.recordedAt,
              collection.enteredPointCollection == (owner.storedDirectory != ChatSession.standaloneProjectKey),
              try canonical(saved) == canonical(expected.request),
              MessageMetadataCodec.decode(human.metadata).contextSummary?.utf8.elementsEqual(
                expected.contextSummary.trimmingCharacters(in: .whitespacesAndNewlines).utf8) == true
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let noticeRow = try validatedNotice(db, rows: rows, expected: expected)
        let humanParts = try parts(db, id: human.id, maximum: expected.compiledContext == nil ? 1 : 2)
        guard let text = humanParts.first, text.type == "text", text.body.utf8.elementsEqual(expected.rawPrompt.utf8),
              humanParts.count == (expected.compiledContext == nil ? 1 : 2)
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        if let compiled = expected.compiledContext {
            guard humanParts[1].type == "compiled_context", humanParts[1].body.utf8.elementsEqual(compiled.utf8)
            else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        }
        let shellParts = try parts(db, id: shell.id, maximum: expected.assistantReport == nil ? 0 : 1)
        if let report = expected.assistantReport {
            guard shellParts.count == 1, shellParts[0].type == "context_assembly",
                  try canonical(JSONDecoder().decode(ContextAssemblyReport.self, from: Data(shellParts[0].body.utf8)))
                    == canonical(report) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        } else if !shellParts.isEmpty { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let identity = try suffixIdentity(human: human, humanParts: humanParts,
                                          notice: noticeRow, shell: shell, shellParts: shellParts)
        return .init(owner: owner, storage: storage, humanRowID: human.rowID, humanCreated: human.created,
                     humanTextPartID: Data(text.id.utf8), assistantRowID: shell.rowID, assistantCreated: shell.created,
                     suffixIdentity: identity)
    }

    /// - Input: validated newest suffix and the optional actual host notice.
    /// - Output: its exact physical row, or nil when there was no notice.
    /// - What: preserve its locators while refusing unexpected notice body or parts.
    /// - Dependencies: bounded part observation.
    private static func validatedNotice(_ db: Connection, rows: [Row],
                                        expected: TaskGuidancePointExpected) throws -> Row? {
        guard let id = expected.knownNoticeID, let body = expected.knownNoticeBody else { return nil }
        guard rows.count == 3, rows[1].id.utf8.elementsEqual(id.utf8),
              rows[1].role == "system", rows[1].finished,
              rows[1].body.utf8.elementsEqual(body.utf8),
              try parts(db, id: id, maximum: 0).isEmpty
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return rows[1]
    }

    private struct SuffixIdentity: Encodable {
        let humanFinished: Bool
        let humanMetadata: Data?
        let humanPartIDs: [Data]
        let noticeRowID: Int64?
        let noticeCreated: Int64?
        let noticeMetadataDigest: String?
        let shellMetadataDigest: String?
        let shellPartIDs: [Data]
        let shellPartDigests: [String]
    }

    /// - Input: the exact existing bounded suffix and its already validated display parts.
    /// - Output: digest of physical identities and supplemental metadata.
    /// - What: a replaced part, changed metadata/notice or authored completion cannot inherit an older CAS.
    ///   Human metadata may be re-serialized in a different field order without changing its typed meaning.
    /// - Dependencies: canonical JSON, exact UTF-8 part identifiers, PointRequestSnapshot.digest.
    private static func suffixIdentity(human: Row, humanParts: [Part], notice: Row?,
                                       shell: Row, shellParts: [Part]) throws -> String {
        let humanMetadata = try human.metadata.map { try JSONValue.decode(Data($0.utf8)).encoded() }
        let value = SuffixIdentity(humanFinished: human.finished, humanMetadata: humanMetadata,
            humanPartIDs: humanParts.map { Data($0.id.utf8) },
            noticeRowID: notice?.rowID, noticeCreated: notice?.created,
            noticeMetadataDigest: notice?.metadata.map(PointRequestSnapshot.digest),
            shellMetadataDigest: shell.metadata.map(PointRequestSnapshot.digest),
            shellPartIDs: shellParts.map { Data($0.id.utf8) },
            shellPartDigests: shellParts.map { PointRequestSnapshot.digest($0.body) })
        return PointRequestSnapshot.digest(String(decoding: try canonical(value), as: UTF8.self))
    }

    private struct Part {
        let id: String
        let type: String
        let body: String
    }

    /// - Input: exact message identifier and maximum allowed part count.
    /// - Output: bounded ordered identities and bodies, or refusal on extra or invalid parts.
    /// - What: compare only the saved expected display sequence without a history scan.
    /// - Dependencies: SQLite BINARY lookup, strictPointTaskText.
    private static func parts(_ db: Connection, id: String, maximum: Int) throws -> [Part] {
        let query = try db.prepare("""
          SELECT CASE WHEN length(CAST(id AS BLOB))<=4096 THEN CAST(id AS BLOB) END,
            CASE WHEN length(CAST(type AS BLOB))<=32 THEN CAST(type AS BLOB) END,
            CASE WHEN length(CAST(content AS BLOB))<=8388608 THEN CAST(content AS BLOB) END,sequence_order,
            typeof(id)='text' AND typeof(type)='text' AND typeof(content)='text'
              AND tool_name IS NULL AND tool_args IS NULL AND tool_result IS NULL AND tool_call_id IS NULL
          FROM main.message_parts WHERE message_id=? COLLATE BINARY ORDER BY sequence_order,rowid LIMIT ?
          """, id, Int64(maximum + 1))
        var result: [Part] = []
        while let row = try query.failableNext() {
            guard result.count < maximum, row.count == 5, row[4] as? Int64 == 1,
                  row[3] as? Int64 == Int64(result.count),
                  let partID = DatabaseManager.strictPointTaskText(row[0]), !partID.isEmpty, !partID.utf8.contains(0),
                  let type = DatabaseManager.strictPointTaskText(row[1]), let body = DatabaseManager.strictPointTaskText(row[2])
            else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            result.append(.init(id: partID, type: type, body: body))
        }
        return result
    }
}
