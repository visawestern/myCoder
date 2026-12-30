import Foundation
import SQLite
import MyCoderCore

/// One tiny, trusted-storage handoff source. It is not a raw ordinary history,
/// an action authorization, or a model-produced claim that work was completed.
package struct ProjectContinuationStoredTail: Sendable {
    package let owner: OrdinaryStoredHistoryOwner
    package let storage: LocalCommandStorageStamp
    package let rows: [Message]
    package let rowIDs: [Int64]
    let createdSeconds: [Int64]
    let partPositions: [[PartPosition]]

    struct PartPosition: Equatable, Sendable {
        let rowID: Int64
        let sequence: Int64
    }

    /// - Input: another coherent snapshot from the same exact source.
    /// - Output: true only if every relevant row incarnation and data byte matches.
    /// - What: schema generation alone cannot detect a changed/removed/newer message.
    /// - Dependencies: exact row IDs, text/reasoning and interruption markers.
    package func sameEvidence(as other: ProjectContinuationStoredTail) -> Bool {
        owner == other.owner && storage == other.storage && rowIDs == other.rowIDs
            && createdSeconds == other.createdSeconds && partPositions == other.partPositions
            && rows.count == other.rows.count && zip(rows, other.rows).allSatisfy { left, right in
                left.id.utf8.elementsEqual(right.id.utf8) && left.role == right.role
                    && left.content.utf8.elementsEqual(right.content.utf8)
                    && left.reasoning.utf8.elementsEqual(right.reasoning.utf8)
                    && left.directWaitingProviderText.map { Data($0.utf8) } == right.directWaitingProviderText.map { Data($0.utf8) }
                    && left.isFinished == right.isFinished && left.isStreaming == right.isStreaming
                    && left.wasInterrupted == right.wasInterrupted
                    && left.parts.count == right.parts.count
                    && zip(left.parts, right.parts).allSatisfy { lhs, rhs in
                        switch (lhs, rhs) {
                        case (.text(let l), .text(let r)), (.reasoning(let l), .reasoning(let r)):
                            return l.utf8.elementsEqual(r.utf8)
                        default: return false
                        }
                    }
            }
    }
}

extension DatabaseManager {
    /// - Input: exact already-selected persisted project/chat owner and prepared schema receipt.
    /// - Output: newest at most three display-ordered rows, with only text/reasoning evidence.
    /// - What: owner, tail and textual parts are read inside one coherent transaction.
    ///   No tool results, previous unrelated history, viewport fallback, file access or writes.
    /// - Dependencies: exact SQLite connection, LocalCommandStorageStamp, typed interruption metadata.
    package func readProjectContinuationTail(owner: OrdinaryStoredHistoryOwner,
                                             expectedStorage: LocalCommandStorageStamp) throws -> ProjectContinuationStoredTail {
        guard !owner.sessionID.isEmpty, !owner.storedProjectID.isEmpty,
              owner.storedProjectID != ChatSession.standaloneProjectKey,
              owner.storedDirectory.hasPrefix("/"), owner.storedDirectory != "/",
              ![owner.sessionID, owner.storedProjectID, owner.storedDirectory].contains(where: { $0.utf8.contains(0) })
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var result: ProjectContinuationTailSQL.Read?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
                else { throw OrdinaryStoredHistoryReadError.storageChanged }
                try ProjectContinuationTailSQL.requireProjectOwner(owner, on: connection)
                result = try ProjectContinuationTailSQL.read(owner: owner, on: connection)
            }
            guard localCommandStorageStamp(on: connection, expectedGeneration: expectedStorage.generation) == expectedStorage
            else { throw OrdinaryStoredHistoryReadError.storageChanged }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            return ProjectContinuationStoredTail(owner: owner, storage: expectedStorage, rows: result.rows,
                rowIDs: result.rowIDs, createdSeconds: result.createdSeconds, partPositions: result.partPositions)
        }
    }

    /// - Input: exact captured three-row handoff, active assistant ID and optional generated notice.
    /// - Output: true only for the same original source in the current prepared storage.
    /// - What: bounded synchronous check at the physical dispatch boundary, allowing only the
    ///   exact intended appended assistant/notice. Never read or constrain active assistant content.
    /// - Dependencies: lifecycleLock, prepared stamp, exact suffix and source row/part positions.
    package func isProjectContinuationTailCurrentForDispatch(
        _ tail: ProjectContinuationStoredTail, assistantID: String, knownNotice: Message? = nil
    ) -> Bool {
        guard !Task.isCancelled, tail.rows.count == 3, tail.rows[0].role == .user,
              tail.rows[1].role == .assistant, tail.rows[2].role == .user,
              !tail.rows[0].isStreaming, !tail.rows[0].wasInterrupted,
              tail.rows[1].isFinished, tail.rows[1].wasInterrupted, !tail.rows[1].isStreaming,
              !tail.rows[2].isStreaming, !tail.rows[2].wasInterrupted,
              !assistantID.isEmpty, !assistantID.utf8.contains(0),
              !tail.rows.contains(where: { $0.id.utf8.elementsEqual(assistantID.utf8) })
        else { return false }
        if let knownNotice {
            guard knownNotice.role == .system, knownNotice.isFinished, !knownNotice.isStreaming,
                  !knownNotice.id.isEmpty, !knownNotice.id.utf8.contains(0), knownNotice.parts.isEmpty,
                  !knownNotice.id.utf8.elementsEqual(assistantID.utf8),
                  !tail.rows.contains(where: { $0.id.utf8.elementsEqual(knownNotice.id.utf8) })
            else { return false }
        }
        do {
            return try lifecycleLock.withLock {
                guard let connection = db else { return false }
                var valid = false
                try connection.transaction(.deferred) {
                    guard localCommandStorageStamp(on: connection, expectedGeneration: tail.storage.generation) == tail.storage
                    else { return }
                    try ProjectContinuationTailSQL.requireProjectOwner(tail.owner, on: connection)
                    let suffix = try ProjectContinuationTailSQL.verifyDispatchSuffix(owner: tail.owner,
                        assistantID: assistantID, knownNotice: knownNotice, on: connection)
                    let read = try ProjectContinuationTailSQL.read(owner: tail.owner, on: connection, skippingNewest: suffix)
                    let current = ProjectContinuationStoredTail(owner: tail.owner, storage: tail.storage,
                        rows: read.rows, rowIDs: read.rowIDs, createdSeconds: read.createdSeconds,
                        partPositions: read.partPositions)
                    valid = tail.sameEvidence(as: current)
                }
                return valid && !Task.isCancelled
                    && localCommandStorageStamp(on: connection, expectedGeneration: tail.storage.generation) == tail.storage
            }
        } catch { return false }
    }
}

extension DatabaseBridge {
    /// - Input: exact persisted scope and its prepared storage stamp.
    /// - Output: bounded asynchronous tail or a typed failure.
    /// - What: keeps local SQL off the UI and never turns a cancelled read into a fallback.
    /// - Dependencies: DatabaseManager queue and strict continuation-tail reader.
    package func prepareProjectContinuationTail(owner: OrdinaryStoredHistoryOwner,
                                                 expectedStorage: LocalCommandStorageStamp) async throws -> ProjectContinuationStoredTail {
        try Task.checkCancellation()
        let manager = db
        let result: ProjectContinuationStoredTail = try await withCheckedThrowingContinuation { continuation in
            manager.queue.async {
                do {
                    let value = try manager.readProjectContinuationTail(owner: owner, expectedStorage: expectedStorage)
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        try Task.checkCancellation()
        guard manager.localCommandStorageStamp(expectedGeneration: expectedStorage.generation) == expectedStorage else {
            throw OrdinaryStoredHistoryReadError.storageChanged
        }
        return result
    }

    /// - Input: the prior bounded snapshot the actual sender intends to use.
    /// - Output: false if another row, edit, reset, owner or schema superseded it.
    /// - What: recheck after asynchronous compilation without reading full ordinary history.
    /// - Dependencies: strict snapshot and byte-exact evidence comparison.
    package func isProjectContinuationTailCurrent(_ tail: ProjectContinuationStoredTail) async -> Bool {
        do {
            let current = try await prepareProjectContinuationTail(owner: tail.owner, expectedStorage: tail.storage)
            return tail.sameEvidence(as: current)
        } catch {
            return false
        }
    }
}

private enum ProjectContinuationTailSQL {
    // Row LIMIT alone is not a byte limit. Keep the actual source intact or
    // explicitly deny a large/malformed field, never silently clip a proof.
    private static let fieldByteLimit: Int64 = 1_048_576
    private static let identityByteLimit: Int64 = 4_096
    private static let totalByteLimit = 4 * 1_048_576

    struct Read {
        let rows: [Message]
        let rowIDs: [Int64]
        let createdSeconds: [Int64]
        let partPositions: [[ProjectContinuationStoredTail.PartPosition]]
    }

    /// - Input: exact scope and an already opened read snapshot.
    /// - Output: no value on success, otherwise deny a stale/foreign/projectless owner.
    /// - What: the project must exist and be registered to this exact stored directory.
    /// - Dependencies: sessions/projects join and binary identity predicates.
    static func requireProjectOwner(_ owner: OrdinaryStoredHistoryOwner, on connection: Connection) throws {
        let count = try connection.scalar("""
            SELECT count(*) FROM sessions AS s JOIN projects AS p ON p.id = s.project_id COLLATE BINARY
            WHERE s.id = ? COLLATE BINARY AND s.project_id = ? COLLATE BINARY
              AND s.directory = ? COLLATE BINARY AND p.path = ? COLLATE BINARY
              AND typeof(s.id) = 'text' AND typeof(s.project_id) = 'text'
              AND typeof(s.directory) = 'text' AND typeof(p.path) = 'text' AND typeof(p.id) = 'text'
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory, owner.storedDirectory) as? Int64
        guard count == 1 else { throw OrdinaryStoredHistoryReadError.ownerNotFound }
    }

    /// - Input: authorized snapshot owner.
    /// - Output: latest three exact rows in oldest-to-newest order.
    /// - What: apply LIMIT before role validation to avoid skipping a newer
    ///   malformed/system/current row and resurrecting an earlier task.
    /// - Dependencies: indexed chat order, strict UTF-8 row parsing and bounded text parts.
    static func read(owner: OrdinaryStoredHistoryOwner, on connection: Connection,
                     skippingNewest: Int = 0) throws -> Read {
        guard (0...2).contains(skippingNewest) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let query = try connection.prepare("""
            SELECT CASE WHEN length(CAST(id AS BLOB)) <= ? THEN CAST(id AS BLOB) END,
                   CASE WHEN length(CAST(role AS BLOB)) <= 32 THEN CAST(role AS BLOB) END,
                   CASE WHEN length(CAST(content AS BLOB)) <= ? THEN CAST(content AS BLOB) END,
                   CASE WHEN length(CAST(reasoning AS BLOB)) <= ? THEN CAST(reasoning AS BLOB) END,
                   is_finished,
                   CASE WHEN length(CAST(metadata AS BLOB)) <= ? THEN CAST(metadata AS BLOB) END, created_at,
                   typeof(id), typeof(role), typeof(content), typeof(reasoning), typeof(metadata), rowid, is_streaming
            FROM messages WHERE session_id = ? COLLATE BINARY
            ORDER BY created_at DESC, rowid DESC LIMIT 3 OFFSET ?
            """, identityByteLimit, fieldByteLimit, fieldByteLimit, fieldByteLimit, owner.sessionID, Int64(skippingNewest))
        var rows: [Message] = []
        var rowIDs: [Int64] = []
        var createdSeconds: [Int64] = []
        var totalBytes = 0
        var seen = Set<Data>()
        while let fields = try query.failableNext() {
            guard fields.count == 14, let rowID = fields[12] as? Int64, rowID > 0,
                  let created = fields[6] as? Int64 else {
                throw OrdinaryStoredHistoryReadError.invalidRecord
            }
            totalBytes += fields.reduce(0) { $0 + (($1 as? Blob)?.bytes.count ?? 0) }
            guard totalBytes <= totalByteLimit else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            let row = try message(fields)
            rowIDs.append(rowID)
            createdSeconds.append(created)
            guard seen.insert(Data(row.id.utf8)).inserted else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            rows.append(row)
        }
        // The tail query is consumed; textual parts remain in the same read
        // transaction. There are at most three rows, and no tool payload reads.
        var partPositions = Array(repeating: [ProjectContinuationStoredTail.PartPosition](), count: rows.count)
        for index in rows.indices where rows[index].role == .assistant {
            let id = rows[index].id
            let captured = try textualParts(id: id, owner: owner, on: connection)
            totalBytes += captured.bytes
            guard totalBytes <= totalByteLimit else { throw OrdinaryStoredHistoryReadError.invalidRecord }
            rows[index].parts = captured.parts
            partPositions[index] = captured.positions
        }
        return .init(rows: Array(rows.reversed()), rowIDs: Array(rowIDs.reversed()),
                     createdSeconds: Array(createdSeconds.reversed()), partPositions: Array(partPositions.reversed()))
    }

    /// - Input: current chat, expected active assistant and optional exact generated system notice.
    /// - Output: count of exact intended newest rows, or explicit source denial.
    /// - What: verify newest suffix before offsetting it; never materialize active output.
    /// - Dependencies: exact owner transaction, binary row IDs and bounded notice bytes.
    static func verifyDispatchSuffix(owner: OrdinaryStoredHistoryOwner, assistantID: String,
                                     knownNotice: Message?, on connection: Connection) throws -> Int {
        let count = knownNotice == nil ? 1 : 2
        guard assistantID.utf8.count <= Int(identityByteLimit),
              knownNotice.map({ $0.id.utf8.count <= Int(identityByteLimit) && $0.content.utf8.count <= Int(fieldByteLimit) }) ?? true
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let query = try connection.prepare("""
            SELECT CASE WHEN length(CAST(id AS BLOB)) <= ? THEN CAST(id AS BLOB) END,
                   CASE WHEN length(CAST(role AS BLOB)) <= 32 THEN CAST(role AS BLOB) END,
                   typeof(id),typeof(role),
                   CASE WHEN role='system' AND length(CAST(content AS BLOB)) <= ?
                        THEN CAST(content AS BLOB) END,
                   is_finished,is_streaming,
                   CASE WHEN role='system' THEN EXISTS(SELECT 1 FROM message_parts p WHERE p.message_id=messages.id COLLATE BINARY)
                        ELSE 0 END
            FROM messages WHERE session_id=? COLLATE BINARY
            ORDER BY created_at DESC,rowid DESC LIMIT ?
            """, identityByteLimit, fieldByteLimit, owner.sessionID, Int64(count))
        guard let assistant = try query.failableNext(), assistant.count == 8,
              assistant[2] as? String == "text", assistant[3] as? String == "text",
              try text(assistant[0]).utf8.elementsEqual(assistantID.utf8),
              try text(assistant[1]) == "assistant"
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        if let notice = knownNotice {
            guard let row = try query.failableNext(), row.count == 8,
                  row[2] as? String == "text", row[3] as? String == "text",
                  try text(row[0]).utf8.elementsEqual(notice.id.utf8), try text(row[1]) == "system",
                  try text(row[4]).utf8.elementsEqual(notice.content.utf8),
                  row[5] as? Int64 == 1, row[6] as? Int64 == 0, row[7] as? Int64 == 0
            else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        }
        guard try query.failableNext() == nil else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return count
    }

    /// - Input: one raw tail record.
    /// - Output: exact text/role/completion data, without tool-result hydration.
    /// - What: deny null/malformed identifiers, roles, types and completion values.
    /// - Dependencies: strict SQLite blob and metadata decoding.
    private static func message(_ fields: [Binding?]) throws -> Message {
        guard fields.count == 14, let finished = fields[4] as? Int64,
              finished == 0 || finished == 1, let streaming = fields[13] as? Int64,
              streaming == 0 || streaming == 1, let created = fields[6] as? Int64,
              fields[7] as? String == "text", fields[8] as? String == "text", fields[9] as? String == "text",
              ["text", "null"].contains(fields[10] as? String ?? ""),
              ["text", "null"].contains(fields[11] as? String ?? ""),
              fields[10] as? String == "null" || fields[3] != nil,
              fields[11] as? String == "null" || fields[5] != nil
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let id = try text(fields[0])
        guard !id.isEmpty, !id.utf8.contains(0) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        let role: MessageRole
        switch try text(fields[1]) {
        case "user": role = .user
        case "assistant": role = .assistant
        case "system": role = .system
        default: throw OrdinaryStoredHistoryReadError.invalidRecord
        }
        let reasoning = try fields[3].map { try text($0) } ?? ""
        let metadata = try fields[5].map { try text($0) }
        let decoded = MessageMetadataCodec.decode(metadata)
        return Message(id: id, role: role, content: try text(fields[2]), isStreaming: streaming == 1, reasoning: reasoning,
                       isFinished: finished == 1, wasInterrupted: decoded.wasInterrupted,
                       timestamp: Date(timeIntervalSince1970: TimeInterval(created)),
                       directWaitingProviderText: decoded.directWaitingProviderText)
    }

    /// - Input: one already admitted assistant row and its owner.
    /// - Output: only the latest text and latest reasoning fragments, one each.
    /// - What: never read tool arguments, results, hidden other-chat rows or image bytes.
    /// - Dependencies: exact parent join and sequence order with rowid tie-break.
    private static func textualParts(id: String, owner: OrdinaryStoredHistoryOwner,
                                     on connection: Connection) throws
        -> (parts: [MessagePartContent], positions: [ProjectContinuationStoredTail.PartPosition], bytes: Int) {
        var parts: [MessagePartContent] = []
        var positions: [ProjectContinuationStoredTail.PartPosition] = []
        var bytes = 0
        for kind in ["text", "reasoning"] {
            let query = try connection.prepare("""
                SELECT CASE WHEN length(CAST(p.content AS BLOB)) <= ? THEN CAST(p.content AS BLOB) END,
                       typeof(p.content), p.rowid, p.sequence_order
                FROM message_parts AS p JOIN messages AS m ON m.id = p.message_id COLLATE BINARY
                WHERE m.id = ? COLLATE BINARY AND m.session_id = ? COLLATE BINARY
                  AND m.role = 'assistant' AND p.type = ? COLLATE BINARY
                ORDER BY p.sequence_order DESC,p.rowid DESC LIMIT 1
                """, fieldByteLimit, id, owner.sessionID, kind)
            guard let fields = try query.failableNext() else { continue }
            // LIMIT first. A malformed/null latest fragment must not revive
            // an older one even if that older fragment has valid text.
            guard fields.count == 4, fields[1] as? String == "text",
                  let rowID = fields[2] as? Int64, rowID > 0,
                  let sequence = fields[3] as? Int64 else {
                throw OrdinaryStoredHistoryReadError.invalidRecord
            }
            let value = try text(fields[0])
            bytes += value.utf8.count
            positions.append(.init(rowID: rowID, sequence: sequence))
            if kind == "text" { parts.append(.text(value)) }
            else { parts.append(.reasoning(value)) }
        }
        return (parts, positions, bytes)
    }

    /// - Input: raw SQLite text bytes.
    /// - Output: a lossless UTF-8 string or a denial.
    /// - What: no Unicode normalization, repair, implicit role or identity guess.
    /// - Dependencies: SQLite Blob and Swift exact UTF-8 decoding.
    private static func text(_ value: Binding?) throws -> String {
        guard let blob = value as? Blob, let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return text
    }
}
