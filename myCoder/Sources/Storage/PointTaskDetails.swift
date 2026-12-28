import Foundation
import MyCoderCore
import SQLite

/// A read receipt for a single request. Only the exact saved user prompt is
/// read for ownership; assistant content and raw provider responses are not loaded.
package struct PointTaskDetails: Sendable {
    package let events: [PointTaskEvent]
    package let preparations: RecordedLocalPreparationAttempts?
    package let files: PassiveRecordedFileJournal?
    /// Exact retained facts originally selected for this request, not current truth.
    package let verifiedSources: [PointTaskEvent]
    package let references: [PointRequestSnapshot.Reference]

    package init(events: [PointTaskEvent], preparations: RecordedLocalPreparationAttempts?,
                 files: PassiveRecordedFileJournal?, verifiedSources: [PointTaskEvent] = [],
                 references: [PointRequestSnapshot.Reference] = []) {
        self.references = references
        self.events = events
        self.preparations = preparations
        self.files = files
        self.verifiedSources = verifiedSources
    }
}

extension DatabaseManager {
    /// - Input: selected chat, current connection generation and initiating snapshot.
    /// - Output: bounded, source-checked history, or nil on a user-owner mismatch.
    /// - What: never reconstruct the response owner from a neighbouring message.
    /// - Dependencies: saved user/snapshot/event, typed provider facts and passive file journal.
    package func pointTaskDetails(scope: some PointTaskReadingScope, generation: DatabaseStartupReadReceipt,
                                  snapshot: PointRequestSnapshot) throws -> PointTaskDetails? {
        guard let db, preparedReceipt(for: db) == generation else { return nil }
        guard try hasCurrentPointTaskOwner(db, scope: scope, snapshot: snapshot),
              let events = try passivePointEvents(db, scope: scope, generation: generation, snapshot: snapshot)
        else { return nil }
        let assistantOwnershipAtStart = try hasUnambiguousPointTaskAssistant(db, scope: scope, snapshot: snapshot)
        var attempts: RecordedLocalPreparationAttempts? = nil
        var files: PassiveRecordedFileJournal? = nil
        if assistantOwnershipAtStart {
            let metaValue = try db.scalar("""
                SELECT CAST(metadata AS BLOB) FROM messages
                WHERE session_id COLLATE BINARY = ? AND role COLLATE BINARY = 'assistant'
                    AND id COLLATE BINARY = ? AND typeof(metadata) = 'text'
                """, scope.sessionID, snapshot.assistantID)
            if let meta = Self.strictPointTaskText(metaValue), !meta.utf8.contains(0) {
                attempts = MessageMetadataCodec.decode(meta).recordedLocalPreparationAttempts
            }
            if let journalScope = scope.files {
                files = try readPassiveRequestFileJournal(scope: journalScope, expectedGeneration: generation,
                                                          assistantID: snapshot.assistantID)
            }
        }
        guard let verifiedSources = try passivePointVerifiedSources(db, scope: scope, generation: generation,
                                                                  captured: snapshot.sources) else { return nil }
        let references = (snapshot.references ?? []).filter { item in
            guard !item.label.isEmpty, PointTaskEvent.excerpt(item.label) == item.label else { return false }
            if item.kind == .goal { return item.source == nil }
            guard let source = item.source, let project = scope.files else { return false }
            return pointMemoryOwnerProof(scope: project, expectedGeneration: generation,
                requestUserID: snapshot.userID, earlierSourceUserID: source) == .requestAndEarlierSourceOwnerMatched
        }
        // The file reader uses its own read transaction. Recheck ownership
        // after it returns; these separate reads are not an atomic snapshot.
        guard preparedReceipt(for: db) == generation,
              try hasCurrentPointTaskOwner(db, scope: scope, snapshot: snapshot) else { return nil }
        let assistantOwnershipAtEnd = try hasUnambiguousPointTaskAssistant(db, scope: scope, snapshot: snapshot)
        guard preparedReceipt(for: db) == generation else { return nil }
        let attributable = assistantOwnershipAtStart && assistantOwnershipAtEnd
        return .init(events: events, preparations: attributable ? attempts : nil,
                     files: attributable ? files : nil, verifiedSources: verifiedSources, references: references)
    }
}
