import Foundation
import SQLite
import MyCoderCore

/// A conditional recovery of one assistant row, not a normal message save.
package struct InterruptedTurnStorageRepair: Sendable {
    package enum TextEdit: Sendable {
        case unchanged
        case replaceStatuses(offsets: [Int], note: String)
        case insertNoteAtFront(String)
    }

    package let original: Message
    package let content: String
    package let textEdit: TextEdit

    package init(original: Message, content: String, textEdit: TextEdit) {
        self.original = original
        self.content = content
        self.textEdit = textEdit
    }
}

extension DatabaseBridge {
    /// - Input: original lite snapshot, repair plan, and owning session.
    /// - Output: true only after a matching unfinished row is committed.
    /// - What: commits recovery and its marker without re-saving lazy payloads or dropping existing metadata.
    /// - Dependencies: `DatabaseManager.applyInterruptedTurnRepair`, `AppLog`.
    package func persistInterruptedTurnRepair(_ repair: InterruptedTurnStorageRepair, sessionId: String) -> Bool {
        AppLog.attempt("Persist interrupted-turn repair") {
            try db.applyInterruptedTurnRepair(repair, sessionId: sessionId)
        } ?? false
    }
}

extension DatabaseManager {
    private struct InterruptedPart {
        let id: String
        let type: String
        let order: Int64
        let text: String?
    }

    private enum InterruptedRepairConflict: Error {
        case staleWrite
    }

    /// - Input: a repair plan derived from an unfinished assistant snapshot and its session.
    /// - Output: true for a committed repair, false for absent/changed/already finished rows.
    /// - What: updates the body, finish flag, interruption marker and affected text in one transaction.
    /// - Dependencies: SQLite.Connection, interruptedParts, editInterruptedText, MessageMetadataCodec.
    package func applyInterruptedTurnRepair(_ repair: InterruptedTurnStorageRepair, sessionId: String) throws -> Bool {
        let original = repair.original
        guard original.role == .assistant, !original.isFinished, !original.isStreaming else { return false }
        guard let connection = db else { throw DatabaseError.notInitialized }
        var applied = false
        try connection.transaction(.immediate) {
            let rows = try SQLiteSafeQuery.rows(connection.prepare("""
                SELECT content, metadata FROM messages
                WHERE id = ? AND session_id = ? AND role = 'assistant' AND is_finished = 0
                """, original.id, sessionId))
            guard let row = rows.first, let source = row[0] as? String,
                  source.utf8.elementsEqual(original.content.utf8),
                  row[1] == nil || row[1] is String else { return }

            let parts = try interruptedParts(on: connection, messageID: original.id)
            guard parts.count == original.parts.count,
                  zip(parts, parts.dropFirst()).allSatisfy({ $0.0.order < $0.1.order }),
                  zip(parts, original.parts).allSatisfy({ matchesInterruptedPart($0.0, $0.1) }) else { return }

            let markedMetadata = try MessageMetadataCodec.encodeInterruptedRecovery(row[1] as? String)
            try connection.run("""
                UPDATE messages SET is_finished = 1, content = ?, metadata = ?
                WHERE id = ? AND session_id = ? AND role = 'assistant' AND is_finished = 0
                  AND content COLLATE BINARY = ?
                """, repair.content, markedMetadata, original.id, sessionId, original.content)
            guard connection.changes == 1 else { throw InterruptedRepairConflict.staleWrite }

            try editInterruptedText(repair.textEdit, parts: parts, on: connection, messageID: original.id)
            applied = true
        }
        return applied
    }

    /// - Input: current transaction connection and message identifier.
    /// - Output: ordered row identities, types and original text, without rich payload bytes.
    /// - What: reads exactly the part projection used to guard the conditional update.
    /// - Dependencies: `SQLite.Connection`, `SQLiteSafeQuery`.
    private func interruptedParts(on connection: Connection, messageID: String) throws -> [InterruptedPart] {
        let rows = try SQLiteSafeQuery.rows(connection.prepare("""
            SELECT id, type, sequence_order,
                   CASE WHEN type = 'text' THEN content ELSE NULL END
            FROM message_parts WHERE message_id = ? ORDER BY sequence_order
            """, messageID))
        return try rows.map { row in
            guard let id = row[0] as? String, let kind = row[1] as? String, let order = row[2] as? Int64 else {
                throw InterruptedRepairConflict.staleWrite
            }
            return InterruptedPart(id: id, type: kind, order: order, text: row[3] as? String)
        }
    }

    /// - Input: one physical part row and its lite projection.
    /// - Output: true when the visible kind and, for text, the exact source bytes still match.
    /// - What: does not inspect omitted tool arguments, reasoning, images, or other hidden values.
    /// - Dependencies: `MessagePartContent`.
    private func matchesInterruptedPart(_ stored: InterruptedPart, _ projected: MessagePartContent) -> Bool {
        switch projected {
        case .text(let text): return stored.type == "text" && stored.text?.utf8.elementsEqual(text.utf8) == true
        case .reasoning: return stored.type == "reasoning"
        case .toolCall: return stored.type == "tool_call"
        case .stepStart: return stored.type == "step_start"
        case .stepFinish: return stored.type == "step_finish"
        case .image: return stored.type == "image"
        case .routeInfo: return stored.type == "route_info"
        case .compiledContext: return stored.type == "compiled_context"
        case .orchestratorNote: return stored.type == "orchestrator_note"
        case .contextAssembly: return stored.type == "context_assembly"
        }
    }

    /// - Input: planned text-only edit, checked source rows, transaction connection, and message identity.
    /// - Output: none; any missing or changed affected row aborts recovery.
    /// - What: preserves sequence numbers and identifiers of every surviving row.
    /// - Dependencies: `InterruptedTurnStorageRepair.TextEdit`, `SQLite.Connection`.
    private func editInterruptedText(_ edit: InterruptedTurnStorageRepair.TextEdit,
                                     parts: [InterruptedPart], on connection: Connection, messageID: String) throws {
        switch edit {
        case .unchanged:
            break
        case .replaceStatuses(let offsets, let note):
            guard let first = offsets.first, offsets == Array(Set(offsets)).sorted(),
                  offsets.allSatisfy({ parts.indices.contains($0) && parts[$0].type == "text" }) else {
                throw InterruptedRepairConflict.staleWrite
            }
            for offset in offsets {
                let part = parts[offset]
                guard let source = part.text else { throw InterruptedRepairConflict.staleWrite }
                if offset == first {
                    try connection.run("""
                        UPDATE message_parts SET content = ?
                        WHERE id = ? AND message_id = ? AND type = 'text' AND content COLLATE BINARY = ?
                        """, note, part.id, messageID, source)
                } else {
                    try connection.run("""
                        DELETE FROM message_parts
                        WHERE id = ? AND message_id = ? AND type = 'text' AND content COLLATE BINARY = ?
                        """, part.id, messageID, source)
                }
                guard connection.changes == 1 else { throw InterruptedRepairConflict.staleWrite }
            }
        case .insertNoteAtFront(let note):
            let head = parts.first?.order ?? 1
            guard head > Int64.min else { throw InterruptedRepairConflict.staleWrite }
            try connection.run("""
                INSERT INTO message_parts (id, message_id, type, content, sequence_order)
                VALUES (?, ?, 'text', ?, ?)
                """, messageID + "-interrupted-note", messageID, note, head - 1)
            guard connection.changes == 1 else { throw InterruptedRepairConflict.staleWrite }
        }
    }
}
