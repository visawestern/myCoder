import Foundation
import SQLite
import MyCoderCore

/// Exact selected project/chat. No home-directory fallback or file resolution.
package struct PassiveRecordedFileJournalScope: Equatable, Sendable {
    package let sessionID: String
    package let projectRoot: String

    package init?(sessionID: String?, projectRoot: String?, workspaceRoot: String?) {
        guard let sessionID, let projectRoot, let workspaceRoot, !sessionID.isEmpty,
              sessionID.utf8.count <= 1_024, !sessionID.utf8.contains(0),
              projectRoot.utf8.elementsEqual(workspaceRoot.utf8),
              Self.validAbsoluteRoot(projectRoot) else { return nil }
        self.sessionID = sessionID
        self.projectRoot = projectRoot
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID.utf8.elementsEqual(rhs.sessionID.utf8)
            && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
    }

    /// - Input: explicit selected root. - Output: safe canonical lexical root.
    /// - What: reject uncertain aliases/traversal without accessing the filesystem.
    /// - Dependencies: UTF8 and path components.
    private static func validAbsoluteRoot(_ path: String) -> Bool {
        path.hasPrefix("/") && path != "/" && path.utf8.count <= 4_096
            && !path.utf8.contains(0)
            && !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            && path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}

/// Recorded operation only; no current file state, executor identity or Git proof.
package struct PassiveRecordedFileJournal: Equatable, Sendable {
    package enum Operation: String, Equatable, Sendable {
        case write = "write_file"
        case append = "append_file"
        case edit = "edit_file"
    }

    package enum SourceRole: String, Equatable, Sendable {
        case user, assistant, system
    }

    package struct Row: Identifiable, Equatable, Sendable {
        package let id: Int64
        package let operation: Operation
        package let displayPath: String
        /// The journal entry's creation second, not proven file-mutation time.
        package let recordedUTC: String?
        /// Literal can_undo integer (0/1) in this captured database read only.
        /// Not current rollback availability, permission or evidence of success.
        package let storedUndoFlag: Bool?
        /// Only an actually existing same-session message association.
        package let messageID: String?
        /// The existing source row's metadata, not an attributed file-operation actor.
        package let sourceRole: SourceRole?
        package let sourceMessageUTC: String?
        /// Present only for a validated byte change on an unredacted journal path.
        package let change: PassiveRecordedFileChange?

        package init(id: Int64, operation: Operation, displayPath: String, recordedUTC: String?,
                     messageID: String?, sourceRole: SourceRole? = nil, sourceMessageUTC: String? = nil,
                     storedUndoFlag: Bool? = nil, change: PassiveRecordedFileChange? = nil) {
            self.id = id
            self.operation = operation
            self.displayPath = displayPath
            self.recordedUTC = recordedUTC
            self.storedUndoFlag = storedUndoFlag
            self.change = change
            self.messageID = messageID
            self.sourceRole = messageID == nil ? nil : sourceRole
            self.sourceMessageUTC = messageID == nil ? nil : sourceMessageUTC
        }
    }

    package let scope: PassiveRecordedFileJournalScope
    package let generation: DatabaseStartupReadReceipt
    package let rows: [Row]
    package let hasEarlierRecords: Bool
    package let hasOmittedPaths: Bool
}

/// Exact local delivery identity. No mutable scene selection, database
/// reference, route or user action is retained in this value.
package struct PassiveRecordedFileJournalDeliveryAuthority: Equatable, Sendable {
    package let sceneID: UUID
    package let requestID: UUID
    package let selectionGeneration: UUID
    package let scope: PassiveRecordedFileJournalScope
    package let generation: DatabaseStartupReadReceipt
    package let bridgeIdentity: ObjectIdentifier

    /// - Input: explicit request and currently mounted view/bridge identities.
    /// - Output: immutable delivery authority, not storage/action permission.
    /// - What: matches only the exact scene, request, chat/project and prepared generation.
    /// - Dependencies: UUID, ObjectIdentifier and exact scope.
    package init(sceneID: UUID, requestID: UUID, selectionGeneration: UUID, scope: PassiveRecordedFileJournalScope,
                 generation: DatabaseStartupReadReceipt, bridgeIdentity: ObjectIdentifier) {
        self.sceneID = sceneID
        self.requestID = requestID
        self.selectionGeneration = selectionGeneration
        self.scope = scope
        self.generation = generation
        self.bridgeIdentity = bridgeIdentity
    }

    /// - Input: exact current view and prepared bridge identity.
    /// - Output: true only for this still-current owner.
    /// - What: missing/rebound scene or changed database generation never displays old results.
    /// - Dependencies: immutable authority and exact byte scope.
    package func matchesOwner(sceneID: UUID?, selectionGeneration: UUID, scope: PassiveRecordedFileJournalScope?,
                              generation: DatabaseStartupReadReceipt?, bridgeIdentity: ObjectIdentifier) -> Bool {
        self.sceneID == sceneID && self.selectionGeneration == selectionGeneration && self.scope == scope
            && self.generation == generation && self.bridgeIdentity == bridgeIdentity
    }

    /// - Input: actual read result and exact pending request of the current scene.
    /// - Output: true only for the result that belongs to that still-current request.
    /// - What: delayed A/B/A replies cannot replace a newer visit or manual read.
    /// - Dependencies: exact request, owner, scope and database generation.
    package func admits(_ snapshot: PassiveRecordedFileJournal, pendingRequestID: UUID?,
                        sceneID: UUID?, selectionGeneration: UUID, scope: PassiveRecordedFileJournalScope?,
                        generation: DatabaseStartupReadReceipt?, bridgeIdentity: ObjectIdentifier) -> Bool {
        requestID == pendingRequestID && self.scope == snapshot.scope
            && self.generation == snapshot.generation
            && matchesOwner(sceneID: sceneID, selectionGeneration: selectionGeneration, scope: scope,
                            generation: generation, bridgeIdentity: bridgeIdentity)
    }
}

extension DatabaseManager {
    /// Temporary selected metadata from one exact SQLite snapshot, not a file
    /// or rollback handle. Optional message association is checked separately.
    private struct JournalCandidate {
        let rowID: Int64
        let operation: PassiveRecordedFileJournal.Operation
        let displayPath: String
        let recordedUTC: String?
        let candidateMessageID: String?
        let change: PassiveRecordedFileChange?
        let storedUndoFlag: Bool?
    }

    /// Metadata from the exact source message in the same captured transaction.
    struct JournalSourceMetadata {
        let role: PassiveRecordedFileJournal.SourceRole?
        let utc: String?
    }

    /// - Input: exact selected chat/project and expected prepared connection receipt.
    /// - Output: bounded observed journal or nil for uncertain/missing authority.
    /// - What: reads only selected undo metadata from existing shared tables;
    ///   no connection open, schema creation, file/snapshot contents or operation.
    /// - Dependencies: existing prepared connection, exact namespace and SQLite transaction.
    package func readPassiveRecordedFileJournal(
        scope: PassiveRecordedFileJournalScope, expectedGeneration: DatabaseStartupReadReceipt
    ) throws -> PassiveRecordedFileJournal? {
        guard let connection = db, preparedReceipt(for: connection) == expectedGeneration else { return nil }
        let table = ProjectTableNamespace.tableName(projectID: scope.projectRoot, base: "undo_stack")
        var result: PassiveRecordedFileJournal?
        try connection.transaction(.deferred) {
            guard try Self.journalOwnerExists(connection: connection, scope: scope, table: table) else { return }
            let raw = try Self.journalMetadata(connection: connection, scope: scope, table: table)
            let candidates = raw.prefix(50).compactMap { Self.journalCandidate($0, root: scope.projectRoot) }
            let verified = try Self.existingJournalMessages(connection: connection, scope: scope, candidates: candidates)
            let rows = candidates.map { entry in
                let source = entry.candidateMessageID.flatMap { verified[Data($0.utf8)] }
                let messageID = source == nil ? nil : entry.candidateMessageID
                return PassiveRecordedFileJournal.Row(id: entry.rowID, operation: entry.operation,
                    displayPath: entry.displayPath, recordedUTC: entry.recordedUTC,
                    messageID: messageID.map { SecretRedactor.redact($0) },
                    sourceRole: source?.role, sourceMessageUTC: source?.utc, storedUndoFlag: entry.storedUndoFlag,
                    change: entry.change)
            }
            result = .init(scope: scope, generation: expectedGeneration, rows: rows,
                hasEarlierRecords: raw.count > 50, hasOmittedPaths: candidates.count < min(raw.count, 50))
        }
        guard preparedReceipt(for: connection) == expectedGeneration else { return nil }
        return result
    }

    /// - Input: the same captured journal connection and exact request source.
    /// - Output: same-session saved assistant metadata, never message content.
    /// - What: confirm ownership before reading any journal candidate.
    /// - Dependencies: bound SQLite binary identity and existing UTC projection.
    static func requestJournalSource(_ connection: Connection, scope: PassiveRecordedFileJournalScope,
                                     id: String) throws -> JournalSourceMetadata? {
        let statement = try connection.prepare("""
            SELECT CAST(id AS BLOB), created_at FROM messages
            WHERE session_id=? COLLATE BINARY AND id=? COLLATE BINARY
              AND typeof(id)='text' AND role='assistant' COLLATE BINARY LIMIT 1
            """, [scope.sessionID, id])
        guard let row = try statement.failableNext(), row.count == 2,
              strictJournalText(row[0])?.utf8.elementsEqual(id.utf8) == true else { return nil }
        return .init(role: .assistant, utc: (row[1] as? Int64).flatMap(journalUTC))
    }

    /// - Input: one bounded candidate from the exact-source SQL prefilter.
    /// - Output: a proven selected-source row; omitted marks an unavailable proven path.
    /// - What: SQLite's JSON parser alone cannot certify an unambiguous owner or byte change.
    /// - Dependencies: existing strict UTF8 metadata, redaction and validated journal projection.
    static func projectRequestJournalRow(_ raw: [Binding?], scope: PassiveRecordedFileJournalScope,
                                         assistantID: String, source: JournalSourceMetadata)
        -> (row: PassiveRecordedFileJournal.Row?, omitted: Bool) {
        guard raw.count == 6 else { return (nil, false) }
        let metadata = journalObject(strictJournalText(raw[4]))
        guard source.role == .assistant,
              journalMessageID(metadata)?.utf8.elementsEqual(assistantID.utf8) == true,
              let change = PassiveRecordedFileChange(before: metadata?["beforeBlob"] as? String,
                                                     after: metadata?["afterBlob"] as? String) else { return (nil, false) }
        guard let entry = journalCandidate(raw, root: scope.projectRoot), entry.change == change else {
            return (nil, true)
        }
        let projected = PassiveRecordedFileJournal.Row(id: entry.rowID, operation: entry.operation,
            displayPath: entry.displayPath, recordedUTC: entry.recordedUTC,
            messageID: SecretRedactor.redact(assistantID), sourceRole: source.role,
            sourceMessageUTC: source.utc, storedUndoFlag: entry.storedUndoFlag, change: change)
        return (projected, false)
    }

    /// - Input: same captured connection and selected exact owner/namespace.
    /// - Output: existing owned global session and namespaced journal table.
    /// - What: a missing/projectless/foreign session or absent table is unknown, not empty.
    /// - Dependencies: existing sessions and SQLite table catalog.
    static func journalOwnerExists(connection: Connection, scope: PassiveRecordedFileJournalScope,
                                           table: String) throws -> Bool {
        let owner = try connection.prepare("""
            SELECT 1 FROM sessions WHERE id = ? COLLATE BINARY
              AND project_id = ? COLLATE BINARY AND directory = ? COLLATE BINARY LIMIT 1
            """, [scope.sessionID, scope.projectRoot, scope.projectRoot])
        guard try !SQLiteSafeQuery.rows(owner).isEmpty else { return false }
        let existing = try connection.prepare("""
            SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? COLLATE BINARY LIMIT 1
            """, [table])
        return try !SQLiteSafeQuery.rows(existing).isEmpty
    }

    /// - Input: verified existing namespace and exact selected session.
    /// - Output: latest 51 whitelisted rows with bounded paths/association metadata only.
    /// - What: uses existing session/time index; no snapshot ID, file contents, diff or command read.
    /// - Dependencies: fixed action whitelist and deterministic project namespace.
    private static func journalMetadata(connection: Connection, scope: PassiveRecordedFileJournalScope,
                                        table: String) throws -> [[Binding?]] {
        let statement = try connection.prepare("""
            SELECT rowid, CAST(action_type AS BLOB),
              CASE WHEN typeof(target_path) = 'text' AND length(CAST(target_path AS BLOB)) <= 4096
                   THEN CAST(target_path AS BLOB) END,
              created_at,
              CASE WHEN typeof(metadata) = 'text' AND length(CAST(metadata AS BLOB)) <= 4096
                   THEN CAST(metadata AS BLOB) END,
              CASE WHEN typeof(can_undo) = 'integer' AND can_undo IN (0, 1) THEN can_undo END
            FROM "\(table)" WHERE session_id = ? COLLATE BINARY
              AND typeof(action_type) = 'text' AND action_type COLLATE BINARY IN ('write_file', 'append_file', 'edit_file')
            ORDER BY created_at DESC, rowid DESC LIMIT 51
            """, [scope.sessionID])
        return try SQLiteSafeQuery.rows(statement)
    }

    /// - Input: one selected metadata row and exact root.
    /// - Output: printable candidate, or nil for non-project/invalid path.
    /// - What: no current path resolution; lexical relative name is historical text only.
    /// - Dependencies: strict path projection and bounded optional association.
    private static func journalCandidate(_ row: [Binding?], root: String) -> JournalCandidate? {
        guard row.count == 6, let rowID = row[0] as? Int64,
              let rawAction = strictJournalText(row[1]),
              let action = PassiveRecordedFileJournal.Operation(rawValue: rawAction),
              let path = strictJournalText(row[2]), let relative = journalRelativePath(path, root: root) else { return nil }
        let utc = (row[3] as? Int64).flatMap(journalUTC)
        let metadata = journalObject(strictJournalText(row[4]))
        let candidate = journalMessageID(metadata)
        let displayPath = SecretRedactor.redact(relative)
        let change = displayPath.utf8.elementsEqual(relative.utf8)
            ? PassiveRecordedFileChange(before: metadata?["beforeBlob"] as? String, after: metadata?["afterBlob"] as? String)
            : nil
        let storedUndoFlag: Bool? = switch row[5] as? Int64 {
        case .some(0): false
        case .some(1): true
        default: nil
        }
        return JournalCandidate(rowID: rowID, operation: action, displayPath: displayPath, recordedUTC: utc,
                                candidateMessageID: candidate, change: change, storedUndoFlag: storedUndoFlag)
    }

    /// - Input: bounded selected raw SQLite BLOB projected from a TEXT column.
    /// - Output: valid byte-exact UTF8 with no embedded NUL, or unknown.
    /// - What: never use SQLite.swift's C-string TEXT conversion, which can
    ///   truncate at NUL or replace malformed bytes before validation.
    /// - Dependencies: SQLite Blob bytes and strict UTF8 decoding.
    private static func strictJournalText(_ value: Binding?) -> String? {
        guard let blob = value as? Blob, blob.bytes.count <= 4_096,
              !blob.bytes.contains(0), let text = String(bytes: blob.bytes, encoding: .utf8),
              text.utf8.elementsEqual(blob.bytes) else { return nil }
        return text
    }

    /// - Input: recorded target and already verified project root.
    /// - Output: exact lexical relative display path, never an action URL.
    /// - What: reject foreign/alias/traversal/control paths without filesystem access.
    /// - Dependencies: UTF8 prefix and path component checks.
    private static func journalRelativePath(_ path: String, root: String) -> String? {
        let prefix = root + "/"
        guard path.utf8.starts(with: prefix.utf8), path.utf8.count > prefix.utf8.count,
              path.utf8.count <= 4_096, !path.utf8.contains(0),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let relative = String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
        guard relative.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return relative
    }

    /// - Input: stored creation time in seconds. - Output: UTC or unknown.
    /// - What: no invented current timestamp. - Dependencies: Foundation date formatter.
    private static func journalUTC(_ seconds: Int64) -> String? {
        guard (-62_135_596_800...253_402_300_799).contains(seconds) else { return nil }
        return Date.ISO8601FormatStyle(timeZone: .gmt).format(Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// - Input: already bounded stored undo association metadata.
    /// - Output: candidate message ID only, no other payload.
    /// - What: never returns raw metadata or infers an executor.
    /// - Dependencies: JSONSerialization and UTF8 bounds.
    private static func journalObject(_ metadata: String?) -> NSDictionary? {
        guard let metadata, metadata.utf8.count <= 4_096,
              let dictionary = (try? JSONSerialization.jsonObject(with: Data(metadata.utf8))) as? NSDictionary, // best-effort: malformed recorded association stays unknown.
              unambiguousJournalMetadata(metadata, decoded: dictionary) else { return nil }
        return dictionary
    }

    /// - Input: validated metadata. - Output: optional candidate message identifier.
    /// - What: reject invalid text before resolving it against the current chat.
    /// - Dependencies: Foundation.
    private static func journalMessageID(_ dictionary: NSDictionary?) -> String? {
        guard let id = dictionary?["messageId"] as? String, !id.isEmpty, id.utf8.count <= 1_024,
              !id.utf8.contains(0), !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
              else { return nil }
        return id
    }

    /// - Input: a bounded JSONSerialization-validated metadata object.
    /// - Output: whether every raw object member survived decoding.
    /// - What: a duplicate key (including escaped equivalents) or trailing comma
    ///   cannot establish a message association. Valid unrelated fields remain allowed.
    /// - Dependencies: JSON structural bytes and decoded dictionaries/arrays.
    private static func unambiguousJournalMetadata(_ raw: String, decoded: NSDictionary) -> Bool {
        var members = 0
        var quoted = false, escaped = false
        var previousStructuralByte: UInt8?
        for byte in raw.utf8 {
            if quoted {
                if escaped { escaped = false }
                else if byte == 0x5C { escaped = true }
                else if byte == 0x22 { quoted = false }
                continue
            }
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D { continue }
            if (byte == 0x7D || byte == 0x5D), previousStructuralByte == 0x2C { return false }
            previousStructuralByte = byte
            if byte == 0x22 { quoted = true }
            if byte == 0x3A { members += 1 }
        }
        // JSONSerialization can collapse duplicate keys before returning a
        // dictionary. Keep Foundation collection identity instead of collapsing
        // canonically equivalent Swift String keys. The original 4096-byte
        // metadata bound limits this walk; no other field is exposed.
        var pending: [Any] = [decoded]
        while let value = pending.popLast() {
            if let object = value as? NSDictionary {
                guard object.count <= members else { return false }
                members -= object.count
                pending.append(contentsOf: object.allValues)
            } else if let array = value as? NSArray {
                for element in array { pending.append(element) }
            }
        }
        return members == 0
    }

    /// - Input: same selected snapshot and at most 50 candidate message IDs.
    /// - Output: actual same-session message associations and their stored role/UTC.
    /// - What: exact byte keys; no source content, author inference or extra queries.
    /// - Dependencies: bound SQL identities and existing message table.
    private static func existingJournalMessages(connection: Connection, scope: PassiveRecordedFileJournalScope,
                                                candidates: [JournalCandidate]) throws -> [Data: JournalSourceMetadata] {
        let ids = candidates.compactMap(\.candidateMessageID)
        guard !ids.isEmpty else { return [:] }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let bindings: [Binding?] = [scope.sessionID] + ids.map { $0 as Binding? }
        let statement = try connection.prepare("""
            SELECT CAST(id AS BLOB),
              CASE WHEN typeof(role) = 'text' AND length(CAST(role AS BLOB)) <= 32 THEN CAST(role AS BLOB) END,
              created_at
            FROM messages WHERE session_id = ? COLLATE BINARY
              AND typeof(id) = 'text' AND id COLLATE BINARY IN (\(placeholders))
            """, bindings)
        var result: [Data: JournalSourceMetadata] = [:]
        for row in try SQLiteSafeQuery.rows(statement) {
            guard row.count == 3, let id = strictJournalText(row[0]), !id.isEmpty else { continue }
            let role = strictJournalText(row[1]).flatMap(PassiveRecordedFileJournal.SourceRole.init(rawValue:))
            result[Data(id.utf8)] = .init(role: role, utc: (row[2] as? Int64).flatMap(journalUTC))
        }
        return result
    }
}
