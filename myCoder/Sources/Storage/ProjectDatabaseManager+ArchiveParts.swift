import SQLite

extension ProjectDatabaseManager {
    /// - Input: an archive part and the message being imported.
    /// - Output: the physical key to insert or update in this project.
    /// - What: leaves legacy rows alone, except to give a new incoming legacy
    ///   tool call its own physical key when another message already uses its
    ///   bare ID. Repeated imports of either format find the same local slot.
    /// - Dependencies: StoredToolPartIdentity, SQLiteSafeQuery.
    func importedPartID(_ part: ProjectHistoryExporter.ExportedPart, messageID: String) throws -> String {
        guard part.type == "tool_call", let callID = part.toolCallId, !callID.isEmpty else { return part.id }
        let scoped = StoredToolPartIdentity.scoped(messageID: messageID, callID: callID, slot: part.sequenceOrder)
        // Preserve other historical formats and require their physical ownership.
        guard part.id == callID || part.id == scoped else { return part.id }

        let targets = [callID, scoped]
        let rows = try SQLiteSafeQuery.rows(db.prepareRowIterator(
            messageParts.filter(targets.contains(partId))
                .select(partId, partMessageId, partType, partToolCallId, partSequenceOrder)
        ))
        if let current = rows.first(where: { $0[partId] == scoped }) {
            guard current[partMessageId] == messageID, current[partType] == "tool_call",
                  current[partToolCallId] == callID, current[partSequenceOrder] == Int64(part.sequenceOrder) else {
                throw DatabaseError.duplicateEntry
            }
            return scoped
        }
        guard let older = rows.first(where: { $0[partId] == callID }) else { return part.id }
        let isLegacyMatch = older[partType] == "tool_call" && older[partToolCallId] == callID
        if part.id == scoped {
            // A v1 import of an already present v0 slot updates that slot
            // without duplicating its result or renaming the legacy record.
            if isLegacyMatch, older[partMessageId] == messageID,
               older[partSequenceOrder] == Int64(part.sequenceOrder) { return callID }
            return scoped
        }
        guard isLegacyMatch else { throw DatabaseError.duplicateEntry }
        // If another message owns the bare legacy key, preserve it and scope
        // the incoming copy. Otherwise keep an existing legacy key in place.
        return older[partMessageId] == messageID ? callID : scoped
    }
}
