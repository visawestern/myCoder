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
    fileprivate let authoredSuffixIdentity: String

    /// - Input: current persisted terminal suffix observation.
    /// - Output: whether original authored and physical row identities remain exact.
    /// - What: allow the actual assistant answer, but never a replaced human or assistant incarnation.
    /// - Dependencies: captured owner/stamp and immutable authored-suffix digest.
    fileprivate func matchesCompletedSource(_ current: Self) -> Bool {
        owner == current.owner && storage == current.storage
            && humanRowID == current.humanRowID && humanCreated == current.humanCreated
            && humanTextPartID == current.humanTextPartID && assistantRowID == current.assistantRowID
            && assistantCreated == current.assistantCreated && authoredSuffixIdentity == current.authoredSuffixIdentity
    }
}

/// Exact bounded completed Point body and actual persisted tool parts. No ordinary wire ledger is created.
package struct CompletedPointGuidanceStoredObservation: Sendable {
    package let authoredText: String
    package let answer: String
    package let assistantParts: [MessagePartRecord]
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

extension DatabaseManager {
    /// - Input: retained pre-POST stored receipt and original compiler expectation.
    /// - Output: bounded exact current authored/assistant pair and actual persisted tool parts.
    /// - What: re-read the completed Point suffix, without creating an H05 ledger or adopting a changed source.
    /// - Dependencies: lifecycle lock, deferred SQL transaction, raw pair and report validation.
    package func readCompletedTaskGuidancePoint(_ captured: TaskGuidancePointStoredObservation,
        expected: TaskGuidancePointExpected) throws -> CompletedPointGuidanceStoredObservation {
        try Task.checkCancellation()
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: CompletedPointGuidanceStoredObservation?
            try connection.transaction(.deferred) {
                let owner = captured.owner
                guard localCommandStorageStamp(on: connection, expectedGeneration: captured.storage.generation) == captured.storage,
                      try PointGuidanceStoredSQL.ownerMatches(connection, owner: owner) else { throw OrdinaryStoredHistoryReadError.storageChanged }
                let observed = try PointGuidanceStoredSQL.observe(connection, owner: owner, storage: captured.storage,
                    expected: expected, completed: true)
                guard captured.matchesCompletedSource(observed),
                      try PointGuidanceStoredSQL.completedReviewFits(connection, assistantID: expected.request.assistantID)
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                let pair = try wireOwnedPair(connection, owner: owner, userID: expected.request.userID,
                    assistantID: expected.request.assistantID, includeAssistantParts: true)
                // Refuse a conflicting ordinary route receipt rather than manufacturing one for a Point turn.
                guard pair.userRowID == captured.humanRowID, pair.assistantRowID == captured.assistantRowID,
                      pair.authoredBody.utf8.elementsEqual(expected.rawPrompt.utf8), pair.finished, !pair.body.isEmpty,
                      pair.assistantParts.enumerated().allSatisfy({ $0.offset == $0.element.sequenceOrder }),
                      try connection.scalar("SELECT 1 FROM ordinary_wire_ledger WHERE assistant_id=? COLLATE BINARY AND is_current=1 LIMIT 1",
                          expected.request.assistantID) == nil,
                      try PointGuidanceStoredSQL.matchesCompletedReport(pair.assistantParts, expected: expected)
                else { throw OrdinaryStoredHistoryReadError.invalidRecord }
                result = .init(authoredText: pair.authoredBody, answer: pair.body, assistantParts: pair.assistantParts)
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: captured.storage.generation) == captured.storage
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            try Task.checkCancellation()
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return result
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
                        expected: TaskGuidancePointExpected, completed: Bool = false) throws -> TaskGuidancePointStoredObservation {
        let count: Int64 = expected.knownNoticeID == nil ? 2 : 3
        let rows = try suffixRows(db, owner: owner, expected: expected, count: count, completed: completed)
        guard rows.count == Int(count), let shell = rows.first, let human = rows.last,
              shell.id.utf8.elementsEqual(expected.request.assistantID.utf8), shell.role == "assistant",
              completed ? (shell.finished && !shell.body.isEmpty) : (!shell.finished && shell.body.isEmpty),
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
        let shellParts = try initialShellParts(db, shell: shell, expected: expected, completed: completed)
        let identity = try suffixIdentity(human: human, humanParts: humanParts,
                                          notice: noticeRow, shell: shell, shellParts: shellParts)
        let authoredIdentity = try authoredSuffixIdentity(human: human, humanParts: humanParts, notice: noticeRow)
        return .init(owner: owner, storage: storage, humanRowID: human.rowID, humanCreated: human.created,
                     humanTextPartID: Data(text.id.utf8), assistantRowID: shell.rowID, assistantCreated: shell.created,
                     suffixIdentity: identity, authoredSuffixIdentity: authoredIdentity)
    }

    /// - Input: original owner, compiler expectation, required suffix size and phase kind.
    /// - Output: exact newest bounded suffix rows, or refusal.
    /// - What: before POST require the empty-shell suffix; terminal review may ignore later system notices, not a newer human/assistant or changed known notice.
    /// - Dependencies: ordered BINARY SQL query with bounded field projections.
    private static func suffixRows(_ db: Connection, owner: OrdinaryStoredHistoryOwner,
        expected: TaskGuidancePointExpected, count: Int64, completed: Bool) throws -> [Row] {
        let query = try db.prepare("""
          SELECT rowid,created_at,CASE WHEN length(CAST(id AS BLOB))<=4096 THEN CAST(id AS BLOB) END,
            CASE WHEN length(CAST(role AS BLOB))<=32 THEN CAST(role AS BLOB) END,
            CASE WHEN length(CAST(content AS BLOB))<=262144 THEN CAST(content AS BLOB) END,is_finished,
            CASE WHEN length(CAST(metadata AS BLOB))<=262144 THEN CAST(metadata AS BLOB) END,metadata IS NULL,
            typeof(id)='text' AND typeof(role)='text' AND typeof(content)='text'
              AND (metadata IS NULL OR typeof(metadata)='text'),
            (CASE WHEN ? AND role='assistant' COLLATE BINARY THEN
               (reasoning IS NULL OR typeof(reasoning)='text')
               AND (model_id IS NULL OR typeof(model_id)='text') AND (provider_id IS NULL OR typeof(provider_id)='text')
               AND (prompt_tokens IS NULL OR typeof(prompt_tokens)='integer')
               AND (completion_tokens IS NULL OR typeof(completion_tokens)='integer')
               AND (cost_usd IS NULL OR typeof(cost_usd) IN ('integer','real'))
             ELSE reasoning IS NULL AND model_id IS NULL AND provider_id IS NULL AND prompt_tokens IS NULL
               AND completion_tokens IS NULL AND cost_usd IS NULL END)
              AND typeof(is_streaming)='integer' AND is_streaming=0
              AND parent_message_id IS NULL AND edit_of_message_id IS NULL
          FROM main.messages WHERE session_id=? COLLATE BINARY
            AND (NOT ? OR role IN ('user','assistant') OR id=? COLLATE BINARY)
          ORDER BY created_at DESC,rowid DESC LIMIT ?
          """, Int64(completed ? 1 : 0), owner.sessionID, Int64(completed ? 1 : 0), expected.knownNoticeID, count)
        var rows: [Row] = []
        while let row = try query.failableNext() { rows.append(try readRow(row)) }
        return rows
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

    /// - Input: actual assistant row, original compiler report and terminal-state indicator.
    /// - Output: original shell parts if initial, or empty when the terminal pair is checked separately.
    /// - What: the original R7 shell-parts check remains mandatory before first POST or retirement CAS.
    /// - Dependencies: bounded part query and canonical ContextAssemblyReport.
    private static func initialShellParts(_ db: Connection, shell: Row, expected: TaskGuidancePointExpected,
                                          completed: Bool) throws -> [Part] {
        guard !completed else { return [] }
        let shellParts = try parts(db, id: shell.id, maximum: expected.assistantReport == nil ? 0 : 1)
        if let report = expected.assistantReport {
            guard shellParts.count == 1, shellParts[0].type == "context_assembly",
                  try canonical(JSONDecoder().decode(ContextAssemblyReport.self, from: Data(shellParts[0].body.utf8)))
                    == canonical(report) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        } else if !shellParts.isEmpty { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return shellParts
    }

    /// - Input: same read transaction and exact completed assistant ID.
    /// - Output: true only within bounded reasoning, part count and aggregate part bytes.
    /// - What: refuse excessive terminal material before allocation; never treat truncation as verified evidence.
    /// - Dependencies: indexed SQLite length/count aggregation and fixed caps.
    static func completedReviewFits(_ db: Connection, assistantID: String) throws -> Bool {
        guard try db.scalar("""
            SELECT 1 FROM main.messages WHERE id=? COLLATE BINARY
              AND (reasoning IS NULL OR length(CAST(reasoning AS BLOB))<=4194304)
            """, assistantID) as? Int64 == 1 else { return false }
        let rows = try SQLiteSafeQuery.rows(db.prepare("""
            SELECT count(*),coalesce(sum(bytes),0) FROM (
              SELECT coalesce(length(CAST(id AS BLOB)),0)+coalesce(length(CAST(message_id AS BLOB)),0)
                +coalesce(length(CAST(type AS BLOB)),0)+coalesce(length(CAST(content AS BLOB)),0)
                +coalesce(length(CAST(tool_name AS BLOB)),0)+coalesce(length(CAST(tool_args AS BLOB)),0)
                +coalesce(length(CAST(tool_result AS BLOB)),0)+coalesce(length(CAST(tool_call_id AS BLOB)),0) AS bytes
              FROM main.message_parts WHERE message_id=? COLLATE BINARY LIMIT 1025
            )
            """, assistantID))
        guard rows.count == 1, let row = rows.first, row.count == 2,
              let count = row[0] as? Int64, let bytes = row[1] as? Int64 else { return false }
        return count <= 1024 && bytes <= 8_388_608
    }

    /// - Input: exact completed assistant parts and original expected compiler report.
    /// - Output: whether the original context assembly report remains unchanged.
    /// - What: allow real text/reasoning/tool additions, not substituted compiler evidence.
    /// - Dependencies: canonical typed ContextAssemblyReport and exact report count.
    static func matchesCompletedReport(_ parts: [MessagePartRecord], expected: TaskGuidancePointExpected) throws -> Bool {
        let reports = parts.filter { $0.type == "context_assembly" }
        guard let report = expected.assistantReport else { return reports.isEmpty }
        guard reports.count == 1, let text = reports.first?.content else { return false }
        return try canonical(JSONDecoder().decode(ContextAssemblyReport.self, from: Data(text.utf8))) == canonical(report)
    }

    private struct AuthoredSuffixIdentity: Encodable {
        let humanFinished: Bool
        let humanMetadata: Data?
        let humanPartIDs: [Data]
        let noticeRowID: Int64?
        let noticeCreated: Int64?
        let noticeMetadataDigest: String?
    }

    /// - Input: validated authored row, ordered human parts and known optional host notice.
    /// - Output: canonical immutable authored/notice identity digest.
    /// - What: keep terminal provenance independent of the initial mutable assistant shell.
    /// - Dependencies: canonical metadata, exact part identities and PointRequestSnapshot.digest.
    private static func authoredSuffixIdentity(human: Row, humanParts: [Part], notice: Row?) throws -> String {
        let humanMetadata = try human.metadata.map { try JSONValue.decode(Data($0.utf8)).encoded() }
        let value = AuthoredSuffixIdentity(humanFinished: human.finished, humanMetadata: humanMetadata,
            humanPartIDs: humanParts.map { Data($0.id.utf8) }, noticeRowID: notice?.rowID,
            noticeCreated: notice?.created, noticeMetadataDigest: notice?.metadata.map(PointRequestSnapshot.digest))
        return PointRequestSnapshot.digest(String(decoding: try canonical(value), as: UTF8.self))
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
