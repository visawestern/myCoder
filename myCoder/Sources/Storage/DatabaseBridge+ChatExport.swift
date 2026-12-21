import Foundation
import MyCoderCore

extension DatabaseBridge {
    /// - Input: immutable feed snapshot and its exact owning session.
    /// - Output: export-only copies with owned, still-matching lite placeholders filled.
    /// - What: never reads a live or paused turn from disk, or looks up results by a bare call ID.
    /// - Dependencies: getOwnedMessagePartsForExport, mergeExportParts.
    package func hydrateExportSnapshot(_ messages: [Message], ownedBySession sessionID: String) -> [Message] {
        guard !sessionID.isEmpty else { return messages }
        let ids = messages.filter(Self.needsExportParts).map(\.id)
        guard !ids.isEmpty else { return messages }
        let loaded = AppLog.attempt("Read scoped chat export parts") {
            try db.getOwnedMessagePartsForExport(messageIds: ids, sessionID: sessionID)
        } ?? [:]
        return messages.map { message in
            guard Self.needsExportParts(message), let records = loaded[message.id],
                  records.map(\.id) == message.litePartRecordIDs else { return message }
            return mergeExportParts(message, records: records)
        }
    }

    /// - Input: one row from the captured feed snapshot.
    /// - Output: whether this row can need a persisted payload.
    /// - What: the store's exact lite IDs and terminal state are required.
    /// - Dependencies: needsHeavyPartHydration, ToolResultReadLogic.eligibleParts.
    private static func needsExportParts(_ message: Message) -> Bool {
        guard !message.isStreaming, message.role != .assistant || message.isFinished,
              let ids = message.litePartRecordIDs, !ids.isEmpty,
              ids.count == message.parts.count, Set(ids).count == ids.count else { return false }
        return message.parts.contains(where: needsHeavyPartHydration)
            || !ToolResultReadLogic.eligibleParts(in: message).isEmpty
    }

    /// - Input: a row and the owner-checked records with the exact same layout IDs.
    /// - Output: copy with still-missing parts and unambiguous stored outcomes filled.
    /// - What: preserves newer visible text/results; old text calls use the same fallback ID as lite history.
    /// - Dependencies: convertPartRecord, fillHeavyPartPlaceholders, ToolResultReadLogic.
    private func mergeExportParts(_ message: Message, records: [MessagePartRecord]) -> Message {
        let full = records.map { record in
            let part = convertPartRecord(record)
            guard case let .toolCall(name, args, result, callID) = part else { return part }
            let stableID = callID?.isEmpty == false ? callID : record.id
            return .toolCall(name: name, args: args, result: result, callID: stableID)
        }
        var copy = message
        copy.parts = Self.fillHeavyPartPlaceholders(current: message.parts, stored: full) ?? message.parts
        for receipt in ToolResultReadLogic.eligibleParts(in: message).values {
            let index = receipt.ordinal
            guard case let .toolCall(name, args, result, callID) = copy.parts[index], result == nil,
                  case let .toolCall(savedName, _, savedResult?, savedID) = full[index],
                  records[index].id == receipt.recordID,
                  savedName == receipt.toolName, savedID == receipt.callID else { continue }
            copy.parts[index] = .toolCall(name: name, args: args, result: savedResult, callID: callID)
        }
        return copy
    }
}
