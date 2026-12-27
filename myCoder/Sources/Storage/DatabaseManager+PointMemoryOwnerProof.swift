import Foundation
import MyCoderCore
import SQLite

/// A bounded point-in-time ownership check for already known row IDs.
/// This is neither a capability nor a lease; it proves no message body,
/// prompt revision, execution, scene visit, or permission to retrieve data.
package enum PointMemoryOwnerProof: Equatable, Sendable {
    case denied
    /// Only the initiating saved user row is scoped. This says nothing about memory sources.
    case requestOwnerMatched
    /// Both supplied user rows belong to the exact existing project/chat;
    /// the second precedes the first in the stored transcript order.
    case requestAndEarlierSourceOwnerMatched
}

extension DatabaseManager {
    /// - Input: the captured exact project/chat, prepared database generation,
    ///   initiating saved user ID and optional already-known earlier source ID.
    /// - Output: explicit denial or the specific observed ownership proof.
    /// - What: verifies existing identity/ordering metadata only, never reads
    ///   memory, message content, files, settings, or creates any record.
    /// - Dependencies: prepared connection and exact BINARY SQLite keys.
    package func pointMemoryOwnerProof(scope: PassiveRecordedFileJournalScope,
                                       expectedGeneration: DatabaseStartupReadReceipt,
                                       requestUserID: String,
                                       earlierSourceUserID: String? = nil) -> PointMemoryOwnerProof {
        guard Self.validPointMemoryID(scope.sessionID), Self.validPointMemoryID(requestUserID),
              let connection = db, preparedReceipt(for: connection) == expectedGeneration else { return .denied }
        var args: [Binding?] = [scope.sessionID, scope.projectRoot, scope.projectRoot,
                                 scope.projectRoot, requestUserID]
        var sourcePredicate = ""
        if let earlierSourceUserID {
            guard Self.validPointMemoryID(earlierSourceUserID),
                  !earlierSourceUserID.utf8.elementsEqual(requestUserID.utf8) else { return .denied }
            args.append(earlierSourceUserID)
            sourcePredicate = """
                AND EXISTS (
                    SELECT 1 FROM messages AS earlier
                    WHERE earlier.session_id COLLATE BINARY = s.id COLLATE BINARY
                      AND earlier.id COLLATE BINARY = ? AND earlier.role COLLATE BINARY = 'user'
                      AND typeof(earlier.session_id) = 'text' AND typeof(earlier.id) = 'text'
                      AND typeof(earlier.role) = 'text'
                      AND typeof(earlier.created_at) = 'integer' AND typeof(r.created_at) = 'integer'
                      AND (earlier.created_at < r.created_at OR
                          (earlier.created_at = r.created_at AND earlier.rowid < r.rowid))
                )
                """
        }
        do {
            let found = try connection.scalar("""
                SELECT 1 FROM sessions AS s
                JOIN projects AS p ON p.id COLLATE BINARY = s.project_id COLLATE BINARY
                JOIN messages AS r ON r.session_id COLLATE BINARY = s.id COLLATE BINARY
                WHERE s.id COLLATE BINARY = ? AND s.project_id COLLATE BINARY = ?
                  AND s.directory COLLATE BINARY = ? AND p.path COLLATE BINARY = ?
                  AND r.id COLLATE BINARY = ? AND r.role COLLATE BINARY = 'user'
                  AND typeof(s.id) = 'text' AND typeof(s.project_id) = 'text' AND typeof(s.directory) = 'text'
                  AND typeof(p.id) = 'text' AND typeof(p.path) = 'text'
                  AND typeof(r.session_id) = 'text' AND typeof(r.id) = 'text' AND typeof(r.role) = 'text'
                  \(sourcePredicate)
                LIMIT 1
                """, args)
            guard found as? Int64 == 1, preparedReceipt(for: connection) == expectedGeneration
            else { return .denied }
            return earlierSourceUserID == nil ? .requestOwnerMatched : .requestAndEarlierSourceOwnerMatched
        } catch {
            // An unavailable owner check is a refusal, not an empty successful read.
            return .denied
        }
    }

    /// - Input: an already supplied session/message identifier.
    /// - Output: whether its exact bytes can be bound without ambiguous aliases.
    /// - What: refuse missing, padded, oversized or control-bearing text.
    /// - Dependencies: UTF-8 and Foundation character categories.
    private static func validPointMemoryID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.utf8.elementsEqual(id.utf8) && id.utf8.count <= 1_024
            && !id.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
