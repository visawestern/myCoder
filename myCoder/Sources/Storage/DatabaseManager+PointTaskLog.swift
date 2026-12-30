import Foundation
import SQLite
import MyCoderCore

extension DatabaseManager {
    /// - Input: current app database.
    /// - Output: an indexed log per chat, separate from transcript rows.
    /// - What: delete related evidence if the user deletes a chat or rolls back a request.
    /// - Dependencies: sessions and messages.
    static func createPointTaskLog(on db: Connection) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS point_task_log (
              event_id TEXT PRIMARY KEY, session_id TEXT NOT NULL, project_root TEXT NOT NULL,
              request_id TEXT NOT NULL, user_id TEXT NOT NULL, assistant_id TEXT NOT NULL,
              kind TEXT NOT NULL, observed REAL NOT NULL, payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS point_task_scope ON point_task_log(session_id, project_root, observed);
            CREATE INDEX IF NOT EXISTS point_task_reply ON point_task_log(session_id, assistant_id, kind);
            CREATE INDEX IF NOT EXISTS point_task_request_user ON point_task_log(session_id,user_id,project_root)
              WHERE kind='request';
            CREATE UNIQUE INDEX IF NOT EXISTS point_task_once ON point_task_log(session_id, request_id, kind)
              WHERE kind IN ('request','statement','interrupted');
            CREATE TRIGGER IF NOT EXISTS point_task_delete_chat AFTER DELETE ON sessions BEGIN
              DELETE FROM point_task_log WHERE session_id = OLD.id;
            END;
            CREATE TRIGGER IF NOT EXISTS point_task_delete_row AFTER DELETE ON messages BEGIN
              DELETE FROM point_task_log WHERE session_id = OLD.session_id AND
                (user_id = OLD.id OR (assistant_id = OLD.id AND kind IN ('statement','interrupted')));
            END;
            """)
    }

    /// - Input: exact row in the message write transaction.
    /// - Output: a single request and a separate statement when the reply is saved.
    /// - What: retries do not create requests and author claims do not certify work.
    /// - Dependencies: verified user, chat, database and project.
    func recordPointTaskMessage(_ message: Message, sessionID: String) throws {
        guard let db else { throw DatabaseError.notInitialized }
        if message.role == .user, let capture = message.sendInfo?.pointRequest {
            guard let root = try db.scalar("SELECT directory FROM sessions WHERE id=? AND project_id=directory",
                                           sessionID) as? String,
                  capture.belongs(to: sessionID, projectRoot: root == ChatSession.standaloneProjectKey ? "" : root,
                                  userID: message.id, prompt: message.content)
            else { return }
            let event = PointTaskEvent(requestID: capture.requestID, sourceID: message.id, kind: .request,
                                       detail: message.content, occurredAt: capture.recordedAt)
            try Self.insertPointEvent(db, event: event, session: sessionID, root: root,
                                      user: message.id, assistant: capture.assistantID)
        } else if message.role == .assistant, message.isFinished, !message.isStreaming,
                  !message.content.isEmpty || message.wasInterrupted {
            let statement = try db.prepare("""
                SELECT e.project_root, e.request_id, e.user_id FROM point_task_log e
                JOIN sessions s ON s.id=e.session_id AND s.directory=e.project_root AND s.project_id=e.project_root
                WHERE e.session_id=? AND e.assistant_id=? AND e.kind='request' LIMIT 2
                """, [sessionID, message.id])
            let rows = try SQLiteSafeQuery.rows(statement)
            guard rows.count == 1, let row = rows.first, let root = row[0] as? String,
                  let request = row[1] as? String, let user = row[2] as? String else { return }
            let now = Date()
            let event = PointTaskEvent(requestID: request, sourceID: message.id,
                                       kind: message.wasInterrupted ? .interrupted : .statement,
                                       detail: message.content, occurredAt: now, recordedAt: now)
            try Self.insertPointEvent(db, event: event, session: sessionID, root: root,
                                      user: user, assistant: message.id)
        }
    }

    /// - Input: local SQLite task log data.
    /// - Output: scoped evidence or a validation result.
    /// - What: Insert one typed event, ignoring repeat saves by the same request.
    /// - Dependencies: SQLite and PointTaskEvent.
    private static func insertPointEvent(_ db: Connection, event: PointTaskEvent, session: String,
                                         root: String, user: String, assistant: String) throws {
        let payload = Blob(bytes: Array(try JSONEncoder().encode(event)))
        try db.run("""
            INSERT INTO point_task_log(event_id,session_id,project_root,request_id,user_id,assistant_id,
                                       kind,observed,payload) VALUES (?,?,?,?,?,?,?,?,?) ON CONFLICT DO NOTHING
            """, event.id.uuidString, session, root, event.requestID, user, assistant, event.kind.rawValue,
                   event.occurredAt.timeIntervalSince1970, payload)
    }

    /// - Input: a verified workspace scope, generation and optional single request.
    /// - Output: recent observations in event order. Missing scope yields nil.
    /// - What: excludes other tasks before ordering or limiting without reading transcript text.
    /// - Dependencies: current generation and binary SQLite keys.
    package func pointEvents(scope: some PointTaskReadingScope, generation: DatabaseStartupReadReceipt,
                             requestID: String? = nil) throws -> [PointTaskEvent]? {
        guard let db, preparedReceipt(for: db) == generation, try Self.hasPointOwner(db, scope) else { return nil }
        var args: [Binding?] = [scope.sessionID, scope.projectRoot]
        if let requestID { args.append(requestID) }
        let sql = """
            SELECT payload, event_id, kind, request_id FROM point_task_log
            WHERE session_id=? AND project_root=? \(requestID == nil ? "" : "AND request_id=?")
            ORDER BY observed DESC, rowid DESC LIMIT 256
            """
        let result = try SQLiteSafeQuery.rows(db.prepare(sql, args)).reversed().compactMap(Self.decodePointEvent)
        guard preparedReceipt(for: db) == generation else { return nil }
        return result
    }

    /// - Input: already-checked passive request, exact connection and generation.
    /// - Output: at most 256 events belonging to its saved user/assistant pair.
    /// - What: reject damaged or imported foreign pairs before the ranking cap;
    ///   no change to the task log reader used for active context preparation.
    /// - Dependencies: binary SQLite keys and the existing typed event decoder.
    func passivePointEvents(_ db: Connection, scope: some PointTaskReadingScope,
                            generation: DatabaseStartupReadReceipt,
                            snapshot: PointRequestSnapshot) throws -> [PointTaskEvent]? {
        guard preparedReceipt(for: db) == generation,
              [snapshot.requestID, snapshot.userID, snapshot.assistantID].allSatisfy({
                  !$0.isEmpty && $0.utf8.count <= 1_024 && !$0.utf8.contains(0)
              })
        else { return nil }
        let query = try db.prepare("""
            SELECT payload, CAST(event_id AS BLOB), CAST(kind AS BLOB), CAST(request_id AS BLOB)
            FROM point_task_log
            WHERE session_id COLLATE BINARY = ? AND project_root COLLATE BINARY = ?
                AND request_id COLLATE BINARY = ? AND user_id COLLATE BINARY = ?
                AND assistant_id COLLATE BINARY = ? AND typeof(payload) = 'blob' AND length(payload) <= 16384
                AND typeof(event_id) = 'text' AND typeof(kind) = 'text' AND typeof(request_id) = 'text'
                AND length(CAST(event_id AS BLOB)) <= 1024 AND length(CAST(kind AS BLOB)) <= 1024
                AND length(CAST(request_id AS BLOB)) <= 1024
            ORDER BY observed DESC, rowid DESC LIMIT 256
            """, [scope.sessionID, scope.projectRoot, snapshot.requestID, snapshot.userID, snapshot.assistantID])
        let events = try SQLiteSafeQuery.rows(query).reversed().compactMap {
            Self.decodePassivePointEvent($0, userID: snapshot.userID, assistantID: snapshot.assistantID)
        }
        guard preparedReceipt(for: db) == generation else { return nil }
        return events
    }

    /// - Input: one bounded passive event row and the saved owner.
    /// - Output: the existing validated event with matching stored source, or nil.
    /// - What: source labels never acquire an owner from a neighboring or malformed row.
    /// - Dependencies: strict UTF-8 projection and the shared immutable event decoder.
    static func decodePassivePointEvent(_ row: [Binding?], userID: String,
                                                assistantID: String) -> PointTaskEvent? {
        guard row.count == 4, let id = strictPointTaskText(row[1]),
              let kind = strictPointTaskText(row[2]), let request = strictPointTaskText(row[3]),
              let event = decodePointEvent([row[0], id, kind, request]) else { return nil }
        let source: String
        switch event.kind {
        case .request: source = userID
        case .statement, .interrupted: source = assistantID
        default: source = "local"
        }
        return event.sourceID.utf8.elementsEqual(source.utf8) ? event : nil
    }

    /// - Input: the current saved request's bounded historical source references.
    /// - Output: only individually proven same-chat events in their captured order.
    /// - What: an embedded snapshot is not proof of a foreign event; no active
    ///   context ranking, selection or task state changes are performed.
    /// - Dependencies: exact saved event, original request pair and strict decoder.
    func passivePointVerifiedSources(_ db: Connection, scope: some PointTaskReadingScope,
                                     generation: DatabaseStartupReadReceipt,
                                     captured: [PointTaskEvent]) throws -> [PointTaskEvent]? {
        guard preparedReceipt(for: db) == generation, captured.count <= 12 else { return nil }
        let grouped = Dictionary(grouping: captured, by: \.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var result: [PointTaskEvent] = []
        for source in captured where grouped[source.id]?.count == 1 {
            guard [source.requestID, source.sourceID].allSatisfy({
                      !$0.isEmpty && $0.utf8.count <= 1_024 && !$0.utf8.contains(0)
                  }),
                  let stored = try Self.sameScopePointSource(db, scope: scope, source: source)
            else { continue }
            // Do not compare Swift String values alone; their equality
            // normalizes distinct UTF-8 spellings.
            if try encoder.encode(stored) == encoder.encode(source) { result.append(stored) }
        }
        return preparedReceipt(for: db) == generation ? result : nil
    }

    /// - Input: a single captured event reference and exact selected owner.
    /// - Output: actual row with matching original request pair, or nil.
    /// - What: no neighbor substitution or reconstructed responsibility.
    /// - Dependencies: binary SQLite identity, original typed event decoder.
    private static func sameScopePointSource(_ db: Connection, scope: some PointTaskReadingScope,
                                             source: PointTaskEvent) throws -> PointTaskEvent? {
        let query = try db.prepare("""
            SELECT e.payload, CAST(e.event_id AS BLOB), CAST(e.kind AS BLOB), CAST(e.request_id AS BLOB),
                   CAST(e.user_id AS BLOB), CAST(e.assistant_id AS BLOB)
            FROM point_task_log e
            JOIN point_task_log o ON o.session_id COLLATE BINARY = e.session_id COLLATE BINARY
                AND o.project_root COLLATE BINARY = e.project_root COLLATE BINARY
                AND o.request_id COLLATE BINARY = e.request_id COLLATE BINARY
                AND o.user_id COLLATE BINARY = e.user_id COLLATE BINARY
                AND o.assistant_id COLLATE BINARY = e.assistant_id COLLATE BINARY
                AND o.kind COLLATE BINARY = 'request'
            WHERE e.session_id COLLATE BINARY = ? AND e.project_root COLLATE BINARY = ?
                AND e.event_id COLLATE BINARY = ? AND e.request_id COLLATE BINARY = ?
                AND typeof(e.payload) = 'blob' AND length(e.payload) <= 16384
                AND typeof(e.event_id) = 'text' AND typeof(e.kind) = 'text' AND typeof(e.request_id) = 'text'
                AND typeof(e.user_id) = 'text' AND typeof(e.assistant_id) = 'text'
                AND length(CAST(e.event_id AS BLOB)) <= 1024 AND length(CAST(e.kind AS BLOB)) <= 1024
                AND length(CAST(e.request_id AS BLOB)) <= 1024
                AND length(CAST(e.user_id AS BLOB)) <= 1024 AND length(CAST(e.assistant_id AS BLOB)) <= 1024
            LIMIT 2
            """, [scope.sessionID, scope.projectRoot, source.id.uuidString, source.requestID])
        let rows = try SQLiteSafeQuery.rows(query)
        guard rows.count == 1, let row = rows.first, row.count == 6,
              let userID = strictPointTaskText(row[4]), !userID.isEmpty, !userID.utf8.contains(0),
              let assistantID = strictPointTaskText(row[5]), !assistantID.isEmpty, !assistantID.utf8.contains(0)
        else { return nil }
        return decodePassivePointEvent(Array(row.prefix(4)), userID: userID, assistantID: assistantID)
    }

    /// - Input: operator action targeting an existing request and optional evidence subject.
    /// - Output: a newly recorded observation. Rejects empty and cross-request writes.
    /// - What: checks the reference in the same transaction as the append.
    /// - Dependencies: the selected project and the database generation displayed in the sheet.
    @discardableResult
    package func addPointNote(scope: some PointTaskReadingScope, generation: DatabaseStartupReadReceipt,
                              requestID: String, kind: PointTaskEvent.Kind, detail: String,
                              reference: UUID? = nil) throws -> PointTaskEvent {
        guard let db, preparedReceipt(for: db) == generation, ![.request, .statement, .interrupted].contains(kind)
        else { throw DatabaseError.invalidData }
        let date = Date()
        let event = PointTaskEvent(requestID: requestID, sourceID: "local", kind: kind, detail: detail,
                                   reference: reference, occurredAt: date, recordedAt: date)
        guard !event.detail.isEmpty, event.detail == detail.trimmingCharacters(in: .whitespacesAndNewlines)
        else { throw DatabaseError.invalidData }
        try db.transaction(.immediate) {
            guard preparedReceipt(for: db) == generation, try Self.hasPointOwner(db, scope) else {
                throw DatabaseError.invalidData
            }
            let owner = try db.prepare("""
                SELECT user_id, assistant_id FROM point_task_log
                WHERE session_id=? AND project_root=? AND request_id=? AND kind='request'
                """, [scope.sessionID, scope.projectRoot, requestID])
            guard let row = try SQLiteSafeQuery.rows(owner).first, let user = row[0] as? String,
                  let assistant = row[1] as? String else { throw DatabaseError.recordNotFound }
            if let reference {
                let target = try db.scalar("""
                    SELECT kind FROM point_task_log WHERE session_id=? AND project_root=? AND request_id=? AND event_id=?
                    """, scope.sessionID, scope.projectRoot, requestID, reference.uuidString) as? String
                guard let target,
                      (kind.isReview && target == "requirement")
                        || (kind == .withdrawn && ["constraint", "decision", "requirement"].contains(target))
                else { throw DatabaseError.invalidData }
            } else if kind.isReview || kind == .withdrawn {
                throw DatabaseError.invalidData
            }
            try Self.insertPointEvent(db, event: event, session: scope.sessionID, root: scope.projectRoot,
                                      user: user, assistant: assistant)
        }
        return event
    }

    /// - Input: local SQLite task log data.
    /// - Output: scoped evidence or a validation result.
    /// - What: Validate both the project and directory of the exact selected chat.
    /// - Dependencies: SQLite and PointTaskEvent.
    private static func hasPointOwner(_ db: Connection, _ scope: some PointTaskReadingScope) throws -> Bool {
        try db.scalar("SELECT 1 FROM sessions WHERE id=? AND project_id=? AND directory=?",
                      scope.sessionID, scope.projectRoot, scope.projectRoot) as? Int64 == 1
    }

    /// - Input: local SQLite task log data.
    /// - Output: scoped evidence or a validation result.
    /// - What: Reject mismatched event metadata and unsafe text.
    /// - Dependencies: SQLite and PointTaskEvent.
    private static func decodePointEvent(_ row: [Binding?]) -> PointTaskEvent? {
        guard let blob = row[0] as? Blob, blob.bytes.count <= 16_384 else { return nil }
        do {
            let event = try JSONDecoder().decode(PointTaskEvent.self, from: Data(blob.bytes))
            guard event.id.uuidString == row[1] as? String, event.kind.rawValue == row[2] as? String,
                  let requestID = row[3] as? String, event.requestID.utf8.elementsEqual(requestID.utf8),
                  event.detail == PointTaskEvent.excerpt(event.detail) else { return nil }
            return event
        } catch {
            return nil
        }
    }
}
