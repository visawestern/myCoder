import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: exact observed fresh human row, retained owner and original text.
    /// - Output: current same stored human and route, or refusal.
    /// - What: compilation may append one context audit part and the assistant shell,
    ///   never replace the initial human identity or introduce a newer human.
    /// - Dependencies: same connection/schema, BINARY keys, bounded indexed row/part checks.
    package func isRoutedGuidanceHumanCurrent(_ observed: TaskGuidanceStoredHumanObservation,
                                               rawPrompt: String, allowsCompiledContext: Bool) throws -> Bool {
        let owner = observed.owner
        guard observed.record.content.utf8.elementsEqual(rawPrompt.utf8),
              observed.parts.count == 1, let part = observed.parts.first else { return false }
        try TaskGuidanceHumanSQL.validate(owner: owner, userID: observed.record.id, expectation: .exact(rawPrompt))
        let root = owner.storedProjectID == ChatSession.standaloneProjectKey
            ? ChatSession.standaloneProjectKey : owner.storedDirectory
        return try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            var readStamp: PassiveVisualHistoryReadStamp?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: observed.storage.generation) == observed.storage,
                      try PassiveVisualHistorySQL.ownsSession(connection, sessionID: owner.sessionID,
                          projectRoot: root, directory: owner.storedDirectory),
                      let observedStamp = try PassiveVisualHistorySQL.readStamp(connection) else { return }
                readStamp = observedStamp
                try TaskGuidanceHumanSQL.requireOwner(owner, connection: connection)
                // Unlike a passive history preview, a guided physical POST requires
                // the exact active ordinary chat, including the standalone sentinel.
                guard try connection.scalar("""
                    SELECT 1 FROM main.sessions s LEFT JOIN main.projects p ON p.id=s.project_id COLLATE BINARY
                    WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY
                      AND typeof(s.is_archived)='integer' AND s.is_archived=0
                      AND s.parent_session_id IS NULL AND s.subagent_status IS NULL
                      AND (s.project_id=? COLLATE BINARY OR (p.id IS NOT NULL AND p.archived_at IS NULL))
                    LIMIT 1
                    """, owner.sessionID, owner.storedProjectID, owner.storedDirectory, ChatSession.standaloneProjectKey) as? Int64 == 1
                else { return }
                let rows = try connection.prepare("""
                    SELECT 1 FROM messages m WHERE m.rowid=? AND m.created_at=?
                      AND m.id=? COLLATE BINARY AND m.session_id=? COLLATE BINARY AND m.role='user' COLLATE BINARY
                      AND typeof(m.content)='text' AND CAST(m.content AS BLOB)=?
                      AND m.parent_message_id IS NULL AND m.edit_of_message_id IS NULL
                      AND m.reasoning IS NULL AND m.model_id IS NULL AND m.provider_id IS NULL
                      AND m.prompt_tokens IS NULL AND m.completion_tokens IS NULL AND m.cost_usd IS NULL
                      AND typeof(m.is_streaming)='integer' AND m.is_streaming=0
                      AND NOT EXISTS(SELECT 1 FROM messages newer WHERE newer.session_id=m.session_id COLLATE BINARY
                        AND newer.role='user' COLLATE BINARY
                        AND (newer.created_at>m.created_at OR (newer.created_at=m.created_at AND newer.rowid>m.rowid)))
                    """, observed.rowID, observed.createdAtSeconds, observed.record.id, owner.sessionID, Blob(bytes: Array(rawPrompt.utf8)))
                guard try rows.failableNext()?[0] as? Int64 == 1 else { return }
                let parts = try connection.prepare("""
                    SELECT 1 FROM message_parts p WHERE p.id=? COLLATE BINARY AND p.message_id=? COLLATE BINARY
                      AND p.type='text' COLLATE BINARY AND p.sequence_order=0
                      AND typeof(p.content)='text' AND CAST(p.content AS BLOB)=?
                      AND p.tool_name IS NULL AND p.tool_args IS NULL AND p.tool_result IS NULL AND p.tool_call_id IS NULL
                      AND (SELECT count(*) FROM message_parts candidate WHERE candidate.message_id=p.message_id COLLATE BINARY)<=2
                      AND NOT EXISTS(SELECT 1 FROM message_parts extra WHERE extra.message_id=p.message_id COLLATE BINARY
                        AND extra.id<>p.id COLLATE BINARY AND (?=0 OR extra.type<>'compiled_context' COLLATE BINARY OR extra.sequence_order<>1))
                    """, part.id, observed.record.id, Blob(bytes: Array(rawPrompt.utf8)), Int64(allowsCompiledContext ? 1 : 0))
                current = try parts.failableNext()?[0] as? Int64 == 1
            }
            guard current, let readStamp, try PassiveVisualHistorySQL.readStamp(connection) == readStamp else { return false }
            return localCommandStorageStamp(on: connection, expectedGeneration: observed.storage.generation) == observed.storage
        }
    }
}
