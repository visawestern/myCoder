import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: Exact connection, saved owner and user/assistant row IDs.
    /// - Output: Validated chronological owned pair and exact current source digest.
    /// - What: Read indexed raw user/assistant ownership plus full requested parts and finish state.
    /// - Dependencies: SQLite query, wireParts, authoredHash.
    func wireOwnedPair(_ connection: Connection, owner: OrdinaryStoredHistoryOwner,
                       userID: String, assistantID: String, includeAssistantParts: Bool = false) throws -> OrdinaryWireOwnedPair {
        guard [owner.sessionID, owner.storedProjectID, owner.storedDirectory, userID, assistantID]
                .allSatisfy({ !$0.utf8.contains(0) }),
              !owner.sessionID.isEmpty, !owner.storedProjectID.isEmpty, !userID.isEmpty, !assistantID.isEmpty
        else { throw OrdinaryWireLedgerError.invalidOwner }
        let rows = try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT u.rowid,a.rowid,CAST(u.content AS BLOB),CASE WHEN ? THEN CAST(a.content AS BLOB) ELSE X'' END,
                   a.is_finished,CASE WHEN ? THEN CAST(a.reasoning AS BLOB) ELSE NULL END,
                   (a.prompt_tokens IS NOT NULL OR a.completion_tokens IS NOT NULL OR a.cost_usd IS NOT NULL)
            FROM sessions s JOIN messages u ON u.session_id=s.id COLLATE BINARY
              JOIN messages a ON a.session_id=s.id COLLATE BINARY
            WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY
              AND u.id=? COLLATE BINARY AND a.id=? COLLATE BINARY
              AND u.role='user' AND a.role='assistant'
              AND typeof(u.content)='text' AND typeof(a.content)='text'
              AND (a.reasoning IS NULL OR typeof(a.reasoning)='text')
              AND (u.created_at<a.created_at OR (u.created_at=a.created_at AND u.rowid<a.rowid))
              AND NOT EXISTS (SELECT 1 FROM messages x WHERE x.session_id=s.id COLLATE BINARY
                    AND x.role IN ('user','assistant')
                    AND (x.created_at>u.created_at OR (x.created_at=u.created_at AND x.rowid>u.rowid))
                    AND (x.created_at<a.created_at OR (x.created_at=a.created_at AND x.rowid<a.rowid)))
            """, Int64(includeAssistantParts ? 1 : 0), Int64(includeAssistantParts ? 1 : 0),
            owner.sessionID, owner.storedProjectID, owner.storedDirectory, userID, assistantID))
        guard rows.count == 1, let row = rows.first, row.count == 7,
              let userRowID = row[0] as? Int64, let assistantRowID = row[1] as? Int64,
              let finished = row[4] as? Int64, finished == 0 || finished == 1,
              let hadUsage = row[6] as? Int64, hadUsage == 0 || hadUsage == 1
        else { throw OrdinaryWireLedgerError.invalidOwner }
        let body = try wireText(row[2])
        return .init(owner: owner, userRowID: userRowID, assistantRowID: assistantRowID,
                     authoredHash: OrdinaryWireLedgerCodec.authoredHash(body: body,
                        parts: try wireParts(connection, messageID: userID)),
                     authoredBody: body, finished: finished == 1, body: try wireText(row[3]), reasoning: try wireOptionalText(row[5]),
                     assistantParts: includeAssistantParts ? try wireParts(connection, messageID: assistantID) : [],
                     hadUsage: hadUsage == 1)
    }

    /// Recheck the initial human/shell suffix under the same immediate
    /// transaction that claims the attempt. Unexpected notices/trailing
    /// rows cannot be silently swallowed between preparation and claim.
    /// - Input: Current transaction, exact owner and captured authored proof.
    /// - Output: Void on identical known notices and final assistant shell.
    /// - What: Reject inserted/edited/trailing source rows between preparation and claim.
    /// - Dependencies: SQLite exact chronological suffix query.
    func verifyOrdinaryWireClaimSuffix(_ connection: Connection, owner: OrdinaryStoredHistoryOwner,
                                       proof: OrdinaryWireAuthoredProof) throws {
        let statement = try connection.prepare("""
            SELECT x.rowid,CAST(x.id AS BLOB),CAST(x.role AS BLOB),CAST(x.content AS BLOB),x.is_finished,
                   EXISTS(SELECT 1 FROM message_parts p WHERE p.message_id=x.id COLLATE BINARY)
            FROM messages x JOIN messages u ON u.rowid=? AND u.session_id=x.session_id COLLATE BINARY
            WHERE x.session_id=? COLLATE BINARY
              AND (x.created_at>u.created_at OR (x.created_at=u.created_at AND x.rowid>u.rowid))
            ORDER BY x.created_at,x.rowid
            """, proof.userRowID, owner.sessionID)
        for notice in proof.knownNotices {
            guard let row = try statement.failableNext(), row.count == 6,
                  try wireText(row[1]).utf8.elementsEqual(notice.rowID.utf8),
                  try wireText(row[2]) == "system",
                  try wireText(row[3]).utf8.elementsEqual(notice.content.utf8),
                  row[4] as? Int64 == 1, row[5] as? Int64 == 0
            else { throw OrdinaryWireLedgerError.invalidOwner }
        }
        guard let shell = try statement.failableNext(), shell.count == 6,
              shell[0] as? Int64 == proof.assistantRowID,
              try wireText(shell[1]).utf8.elementsEqual(proof.assistantID.utf8),
              try wireText(shell[2]) == "assistant",
              try statement.failableNext() == nil
        else { throw OrdinaryWireLedgerError.invalidOwner }
    }

    /// - Input: Connection and byte-exact parent message ID.
    /// - Output: Ordered full stored part records.
    /// - What: Preserve every text/argument/result value and nil versus empty.
    /// - Dependencies: wireText, wireOptionalText, SQLite query.
    private func wireParts(_ connection: Connection, messageID: String) throws -> [MessagePartRecord] {
        let rows = try connection.prepare("""
            SELECT CAST(id AS BLOB),CAST(message_id AS BLOB),CAST(type AS BLOB),CAST(content AS BLOB),
                CAST(tool_name AS BLOB),CAST(tool_args AS BLOB),CAST(tool_result AS BLOB),CAST(tool_call_id AS BLOB),
                sequence_order,
                typeof(id)='text' AND typeof(message_id)='text' AND typeof(type)='text'
                    AND (content IS NULL OR typeof(content)='text')
                    AND (tool_name IS NULL OR typeof(tool_name)='text')
                    AND (tool_args IS NULL OR typeof(tool_args)='text')
                    AND (tool_result IS NULL OR typeof(tool_result)='text')
                    AND (tool_call_id IS NULL OR typeof(tool_call_id)='text')
            FROM message_parts WHERE message_id=? COLLATE BINARY ORDER BY sequence_order,rowid
            """, messageID)
        var result = [MessagePartRecord]()
        while let row = try rows.failableNext() {
            guard row.count == 10, row[9] as? Int64 == 1, let order = row[8] as? Int64
            else { throw OrdinaryWireLedgerError.invalidLedger }
            let id = try wireText(row[0]), source = try wireText(row[1])
            guard !id.isEmpty, !id.utf8.contains(0), source.utf8.elementsEqual(messageID.utf8)
            else { throw OrdinaryWireLedgerError.invalidLedger }
            result.append(.init(id: id, messageId: source, type: try wireText(row[2]),
                content: try wireOptionalText(row[3]), toolName: try wireOptionalText(row[4]), toolArgs: try wireOptionalText(row[5]),
                toolResult: try wireOptionalText(row[6]), toolCallId: try wireOptionalText(row[7]), sequenceOrder: Int(order)))
        }
        return result
    }

    private static let wireLedgerColumns = """
        CAST(session_id AS BLOB),CAST(project_id AS BLOB),CAST(directory AS BLOB),CAST(user_id AS BLOB),
        CAST(assistant_id AS BLOB),CAST(attempt_id AS BLOB),user_rowid,assistant_rowid,
        authored_hash,CAST(incarnation AS BLOB),CAST(writer_epoch AS BLOB),revision,body_revision,is_current,CAST(state AS BLOB),payload
        """

    /// - Input: Connection and exact assistant ID.
    /// - Output: Current verified ledger or nil.
    /// - What: Decode one current attempt; reject duplicate or malformed rows.
    /// - Dependencies: wireLedgerColumns, decodeWireLedger.
    func currentWireLedger(_ connection: Connection, assistantID: String) throws -> OrdinaryRecordedWireLedger? {
        let statement = try connection.prepare("""
            SELECT \(Self.wireLedgerColumns) FROM ordinary_wire_ledger
            WHERE assistant_id=? COLLATE BINARY AND is_current=1
            """, assistantID)
        guard let row = try statement.failableNext() else { return nil }
        let decoded = try decodeWireLedger(row)
        guard try statement.failableNext() == nil else { throw OrdinaryWireLedgerError.invalidLedger }
        return decoded
    }

    /// One same-transaction scan of ledger evidence; raw current message rows
    /// are independently present, not required to be hydrated again.
    /// Any stale/corrupt ledger is explicit failure, never a partial claim.
    /// - Input: Connection, exact owner and same-snapshot raw entries.
    /// - Output: Valid and explicitly rejected typed ledger evidence.
    /// - What: Validate every current/retired durable source against unchanged raw rows and authorship.
    /// - Dependencies: decodeWireLedger, authoredHash.
    func readOrdinaryWireEvidence(_ connection: Connection, owner: OrdinaryStoredHistoryOwner,
                                  entries: [OrdinaryStoredHistoryEntry]) throws
        -> (valid: [OrdinaryRecordedWireLedger], rejected: [OrdinaryRejectedWireLedger]) {
        let query = try connection.prepare("""
            SELECT \(Self.wireLedgerColumns) FROM ordinary_wire_ledger
            WHERE session_id=? COLLATE BINARY
            ORDER BY assistant_rowid,is_current,rowid
            """, owner.sessionID)
        var exact = [Data: OrdinaryStoredHistoryEntry]()
        for e in entries {
            guard exact.updateValue(e, forKey: Data(e.record.id.utf8)) == nil
            else { throw OrdinaryWireLedgerError.invalidLedger }
        }
        var result: [OrdinaryRecordedWireLedger] = []
        var rejected: [OrdinaryRejectedWireLedger] = []
        var digests = [Data: Data]()
        while let row = try query.failableNext() {
            let evidence = try decodeWireLedger(row)
            let t = evidence.turn
            guard evidence.storedOwner == owner,
                  let user = exact[Data(t.owner.userID.utf8)], let assistant = exact[Data(t.owner.assistantID.utf8)],
                  user.record.role == "user", assistant.record.role == "assistant",
                  user.rowID == evidence.userRowID, assistant.rowID == evidence.assistantRowID
            else {
                rejected.append(.init(assistantID: t.owner.assistantID, attemptID: t.owner.attemptID,
                                      state: t.state, isCurrent: evidence.isCurrent))
                continue
            }
            let key = Data(user.record.id.utf8)
            let hash = digests[key] ?? OrdinaryWireLedgerCodec.authoredHash(body: user.record.content, parts: user.parts)
            digests[key] = hash
            guard hash == evidence.authoredHash else {
                rejected.append(.init(assistantID: t.owner.assistantID, attemptID: t.owner.attemptID,
                                      state: t.state, isCurrent: evidence.isCurrent))
                continue
            }
            result.append(evidence)
        }
        return (result, rejected)
    }

    /// - Input: One exact SQLite ledger record.
    /// - Output: Typed current or retired wire ledger, or explicit malformed-row error.
    /// - What: Check type, version, owner, source, incarnation and archive part identity.
    /// - Dependencies: OrdinaryWireLedgerCodec.validate, JSONDecoder.
    private func decodeWireLedger(_ row: [Binding?]) throws -> OrdinaryRecordedWireLedger {
        guard row.count == 16, let urow = row[6] as? Int64, let arow = row[7] as? Int64,
              let hash = row[8] as? Blob, hash.bytes.count == 32,
              let revision = row[11] as? Int64, revision >= 0,
              let bodyRevision = row[12] as? Int64, bodyRevision >= -1,
              let current = row[13] as? Int64, current == 0 || current == 1,
              let bytes = row[15] as? Blob
        else { throw OrdinaryWireLedgerError.invalidLedger }
        let session = try wireText(row[0]), project = try wireText(row[1]), directory = try wireText(row[2])
        let user = try wireText(row[3]), assistant = try wireText(row[4]), attempt = try wireText(row[5])
        let incarnationText = try wireText(row[9]), epoch = try wireText(row[10]), state = try wireText(row[14])
        guard let attemptID = UUID(uuidString: attempt), let incarnation = UUID(uuidString: incarnationText),
              UUID(uuidString: epoch) != nil, !project.isEmpty,
              [session, project, directory, user, assistant].allSatisfy({ !$0.utf8.contains(0) })
        else { throw OrdinaryWireLedgerError.invalidLedger }
        let turn: OrdinaryWireHistory.Turn
        let retired: OrdinaryRetiredWirePresentation?
        if current == 1 {
            turn = try JSONDecoder().decode(OrdinaryWireHistory.Turn.self, from: Data(bytes.bytes))
            retired = nil
        } else {
            let archive = try JSONDecoder().decode(OrdinaryRetiredWirePayload.self, from: Data(bytes.bytes))
            turn = archive.turn
            retired = archive.retiredPresentation
            guard archive.retiredPresentation.validatesOwner(assistantID: assistant)
            else { throw OrdinaryWireLedgerError.invalidLedger }
        }
        try OrdinaryWireLedgerCodec.validate(turn)
        guard turn.owner.sessionID.utf8.elementsEqual(session.utf8), turn.owner.userID.utf8.elementsEqual(user.utf8),
              turn.owner.assistantID.utf8.elementsEqual(assistant.utf8), turn.owner.attemptID == attemptID,
              turn.state.rawValue == state, current == 1 || turn.state != .inFlight
        else { throw OrdinaryWireLedgerError.invalidLedger }
        return .init(turn: turn, isCurrent: current == 1, revision: Int(revision), bodyRevision: Int(bodyRevision), userRowID: urow,
                     assistantRowID: arow, retiredPresentation: retired, storedOwner: .init(sessionID: session, storedProjectID: project,
                     storedDirectory: directory), incarnation: incarnation, writerEpoch: epoch, authoredHash: Data(hash.bytes))
    }

    /// - Input: Raw SQLite UTF-8 Blob binding.
    /// - Output: Exact roundtripping UTF-8 text or invalidLedger.
    /// - What: Do not truncate at embedded NUL or normalize stored bytes.
    /// - Dependencies: SQLite.Blob, String UTF-8.
    private func wireText(_ value: Binding?) throws -> String {
        guard let blob = value as? Blob, let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { throw OrdinaryWireLedgerError.invalidLedger }
        return text
    }

    /// - Input: Optional exact SQLite text binding.
    /// - Output: Nil or exact decoded nonnull text.
    /// - What: Retain distinction between not observed and known empty result.
    /// - Dependencies: wireText.
    func wireOptionalText(_ value: Binding?) throws -> String? {
        guard let value else { return nil }
        return try wireText(value)
    }
}
