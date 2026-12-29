import Foundation
import MyCoderCore

/// Convert an owner-checked persisted snapshot into ordinary chronological
/// dialogue. Never treats old rendered cards as exact provider-native events.
package enum OrdinaryStoredHistoryProjection {
    package enum Boundary: Sendable {
        /// Read before creating the current row. Its byte-exact ID cannot be present.
        case beforeUserAppend
        /// Read after the current human row is committed. Its body must still
        /// be the captured human input, and it must be the latest saved row.
        case persistedLatestUser(rawAuthoredText: String)
        /// The active send has already created its exact initial placeholder.
        /// No existing results/text are silently discarded as a retry.
        case persistedCurrentTurn(rawAuthoredText: String, assistantID: String,
                                  assistantPlaceholderBody: String, knownNotices: [ExpectedNotice])
    }

    package struct ExpectedNotice: Sendable {
        package let rowID: String
        package let content: String

        package init(rowID: String, content: String) {
            self.rowID = rowID
            self.content = content
        }
    }

    package struct DisplayOnlyPart: Sendable {
        package let rowID: String
        package let recordID: String
        package let kind: String
    }

    package struct Prepared: Sendable {
        package let prior: [OrdinaryWireHistory.Item]
        package let currentUser: OrdinaryWireHistory.CurrentUser
        /// Actual renderer-only data was intentionally not projected as new
        /// historical dialogue or authority. No stored record was deleted.
        package let displayOnlyParts: [DisplayOnlyPart]
    }

    package enum Failure: Error, Equatable {
        case ownerChanged
        case malformedSnapshot
        case invalidCurrentUser
        case unexpectedCurrentRow
        case missingCurrentRow
        case currentContentChanged
        case unexpectedTrailingRows
        case inconsistentRecordedTurn
        case unsupportedRole
        case unsupportedPart
    }

    private typealias Wire = OrdinaryWireHistory

    /// No exact H02 ledger is admitted until a typed durable storage receipt
    /// exists. A caller-supplied Turn, even with matching IDs, is not proof.
    /// No live SQL, feed, provider, compaction, action, file or mutation.
    /// - Input: Full persisted snapshot, exact owner and current-user boundary.
    /// - Output: Prior ordered history plus the current human and excluded presentation-only kinds.
    /// - What: Project complete saved history without inventing tool results or duplicating the current human.
    /// - Dependencies: validate, endOfPrior, historical.
    package static func prepare(
        snapshot: OrdinaryStoredHistorySnapshot, owner: OrdinaryStoredHistoryOwner,
        expectedStorage: LocalCommandStorageStamp, currentUser: OrdinaryWireHistory.CurrentUser,
        boundary: Boundary, recordedTurns: [OrdinaryWireHistory.Turn] = []
    ) throws -> Prepared {
        guard snapshot.owner == owner, snapshot.storage == expectedStorage else { throw Failure.ownerChanged }
        guard validID(currentUser.rowID), equalBytes(currentUser.sessionID, owner.sessionID) else {
            throw Failure.invalidCurrentUser
        }
        try validate(snapshot.entries, owner: owner)
        let priorEnd = try endOfPrior(snapshot.entries, current: currentUser, boundary: boundary)
        let entries = snapshot.entries.prefix(priorEnd)
        // Never trust an arbitrary or stale per-attempt ledger over the
        // durable message/part snapshot. This inactive candidate only
        // provides historical fallback; typed persisted admission follows.
        guard recordedTurns.isEmpty else { throw Failure.inconsistentRecordedTurn }
        var displayOnly = [DisplayOnlyPart]()
        let prior = try entries.map { Wire.Item.historical(try historical($0, displayOnly: &displayOnly)) }
        return .init(prior: prior, currentUser: currentUser, displayOnlyParts: displayOnly)
    }

    /// - Input: Saved chronological entries and captured exact chat owner.
    /// - Output: Void if identity/order/parts are valid; otherwise throws.
    /// - What: Reject duplicate, foreign or out-of-order persisted rows and parts.
    /// - Dependencies: validID, equalBytes.
    private static func validate(_ entries: [OrdinaryStoredHistoryEntry], owner: OrdinaryStoredHistoryOwner) throws {
        var seenRows = Set<Data>()
        var seenParts = Set<Data>()
        var previous: OrdinaryStoredHistoryEntry?
        for entry in entries {
            let record = entry.record
            guard validID(record.id), equalBytes(record.sessionId, owner.sessionID),
                  seenRows.insert(Data(record.id.utf8)).inserted else { throw Failure.malformedSnapshot }
            if let previous {
                guard previous.createdAtSeconds < entry.createdAtSeconds
                        || (previous.createdAtSeconds == entry.createdAtSeconds && previous.rowID < entry.rowID)
                else { throw Failure.malformedSnapshot }
            }
            var lastOrder: Int?
            for part in entry.parts {
                guard validID(part.id), equalBytes(part.messageId, record.id),
                      seenParts.insert(Data(part.id.utf8)).inserted,
                      lastOrder.map({ part.sequenceOrder >= $0 }) ?? true
                else { throw Failure.malformedSnapshot }
                lastOrder = part.sequenceOrder
            }
            previous = entry
        }
    }

    /// - Input: Ordered saved rows, exact current human and explicit send boundary.
    /// - Output: Index of the first row belonging to the current turn.
    /// - What: Admit only a known append, latest user or initial assistant shell; reject ambiguous retry rows.
    /// - Dependencies: equalBytes, interruption, ExpectedNotice.
    private static func endOfPrior(_ entries: [OrdinaryStoredHistoryEntry], current: Wire.CurrentUser,
                                   boundary: Boundary) throws -> Int {
        let index = entries.firstIndex { equalBytes($0.record.id, current.rowID) }
        switch boundary {
        case .beforeUserAppend:
            guard index == nil else { throw Failure.unexpectedCurrentRow }
            return entries.count
        case .persistedLatestUser(let raw):
            guard let index else { throw Failure.missingCurrentRow }
            let row = entries[index].record
            guard row.role == "user" else { throw Failure.invalidCurrentUser }
            guard equalBytes(row.content, raw) else { throw Failure.currentContentChanged }
            // A retry assistant, later user or other future row requires an
            // explicit current-attempt handoff. Never drop it as if it were
            // already included in the newly appended user.
            guard index == entries.count - 1 else { throw Failure.unexpectedTrailingRows }
            return index
        case .persistedCurrentTurn(let raw, let assistantID, let placeholderBody, let notices):
            guard let index else { throw Failure.missingCurrentRow }
            let row = entries[index].record
            guard row.role == "user" else { throw Failure.invalidCurrentUser }
            guard equalBytes(row.content, raw) else { throw Failure.currentContentChanged }
            guard validID(assistantID), !equalBytes(assistantID, current.rowID),
                  entries.count - index - 1 == notices.count + 1 else { throw Failure.unexpectedTrailingRows }
            let assistant = entries[entries.count - 1]
            // Initial assistant shells may carry renderer metadata only.
            // Any tool card, answer text part, image, reasoning or finished
            // state is evidence that needs a current-attempt handoff instead.
            let allowed = Set(["route_info", "compiled_context", "context_assembly"])
            guard equalBytes(assistant.record.id, assistantID), assistant.record.role == "assistant",
                  !assistant.record.isFinished, !interruption(assistant.record),
                  equalBytes(assistant.record.content, placeholderBody),
                  assistant.record.reasoning?.isEmpty != false,
                  assistant.parts.allSatisfy({ allowed.contains($0.type) })
            else { throw Failure.unexpectedTrailingRows }
            for (entry, notice) in zip(entries[(index + 1)..<(entries.count - 1)], notices) {
                guard validID(notice.rowID), equalBytes(entry.record.id, notice.rowID),
                      entry.record.role == "system", entry.record.isFinished,
                      equalBytes(entry.record.content, notice.content), entry.parts.isEmpty
                else { throw Failure.unexpectedTrailingRows }
            }
            return index
        }
    }

    private static let displayOnly = Set(["reasoning", "step_start", "step_finish", "route_info",
                                          "compiled_context", "orchestrator_note", "context_assembly"])

    /// - Input: One exact saved entry and presentation-only exclusion accumulator.
    /// - Output: Typed historical row with its recorded chronology.
    /// - What: Project human/assistant/system data without reinstating renderer metadata as authority.
    /// - Dependencies: userPieces, assistantPieces, systemPieces.
    private static func historical(_ entry: OrdinaryStoredHistoryEntry,
                                   displayOnly excluded: inout [DisplayOnlyPart]) throws -> Wire.HistoricalRow {
        let record = entry.record
        guard let role = Wire.HistoricalRole(rawValue: record.role) else { throw Failure.unsupportedRole }
        var pieces = [Wire.HistoricalPiece]()
        var dialogueParts = [MessagePartRecord]()
        for part in entry.parts {
            if displayOnly.contains(part.type) {
                excluded.append(.init(rowID: record.id, recordID: part.id, kind: part.type))
            } else {
                dialogueParts.append(part)
            }
        }
        switch role {
        case .user:
            pieces = try userPieces(record: record, parts: dialogueParts)
        case .assistant:
            pieces = try assistantPieces(record: record, parts: dialogueParts)
        case .system:
            // Old system/compaction rows were not authenticated new instructions
            // and cannot activate a cut point. H01 archives them as data.
            pieces = try systemPieces(record: record, parts: dialogueParts)
        }
        let wasInterrupted = interruption(record)
        if role == .assistant && !record.isFinished && !wasInterrupted {
            pieces.append(.storedNote(.init(kind: .unfinishedRow, text: nil)))
        }
        return .init(sessionID: record.sessionId, rowID: record.id, role: role,
                     pieces: pieces, wasInterrupted: role == .assistant && wasInterrupted)
    }

    /// One historical human message, not a sequence of fabricated user turns.
    /// Text body is authoritative local human input; conflicting display
    /// text is preserved as inert evidence, never as a second human request.
    /// - Input: Saved human record and ordered dialogue-bearing parts.
    /// - Output: One authored human content item plus explicit unresolved display notes.
    /// - What: Keep the original body/attachment order and never fabricate an extra human message.
    /// - Dependencies: imagePart, equalBytes, Wire.Content.
    private static func userPieces(record: MessageRecord, parts: [MessagePartRecord]) throws -> [Wire.HistoricalPiece] {
        var structured = [Wire.Part]()
        var notes = [Wire.HistoricalPiece]()
        let texts = parts.filter { $0.type == "text" }.compactMap(\.content)
        let mergedText = texts.reduce(into: Data()) { $0.append(contentsOf: $1.utf8) }
        let textMismatch = !texts.isEmpty && mergedText != Data(record.content.utf8)
        for part in parts {
            switch part.type {
            case "text":
                if let text = part.content {
                    if textMismatch {
                        notes.append(.storedNote(.init(kind: .displayTextMismatch, text: text)))
                    } else { structured.append(.text(text)) }
                } else {
                    notes.append(.storedNote(.init(kind: .unknownText, text: nil)))
                }
            case "image":
                if let image = imagePart(part.content) { structured.append(image) }
                else { notes.append(.storedNote(.init(kind: .unknownImage, text: part.content))) }
            default:
                // The ordinary writer never stores a tool exchange in a human row.
                throw Failure.unsupportedPart
            }
        }
        // Preserve each contradictory recorded display part in the archive,
        // without treating it as a second human message.
        if (texts.isEmpty || textMismatch) && !record.content.isEmpty {
            structured.insert(.text(record.content), at: 0)
        }
        let hasAttachment = structured.contains { part in
            if case .text = part { return false }
            return true
        }
        let body = Wire.Content(record.content, parts: hasAttachment ? structured : nil)
        return [.content(body)] + notes
    }

    /// - Input: Saved assistant record and ordered dialogue-bearing parts.
    /// - Output: Typed content, tool observations and unresolved body evidence.
    /// - What: Retain actual saved tool arguments/result nulls without inventing native rounds.
    /// - Dependencies: Wire.HistoricalTool, preserveUnplacedBody.
    private static func assistantPieces(record: MessageRecord,
                                        parts: [MessagePartRecord]) throws -> [Wire.HistoricalPiece] {
        var pieces = [Wire.HistoricalPiece]()
        var textParts = [String]()
        for part in parts {
            switch part.type {
            case "text":
                if let text = part.content {
                    pieces.append(.content(.init(text)))
                    textParts.append(text)
                } else {
                    pieces.append(.storedNote(.init(kind: .unknownText, text: nil)))
                }
            case "tool_call":
                pieces.append(.tool(.init(name: part.toolName, recordedID: part.toolCallId,
                                          recordedArguments: part.toolArgs, recordedResult: part.toolResult)))
            case "image":
                // Displayed tool screenshot archive, not an invented provider
                // assistant multimodal message sent to the model previously.
                pieces.append(.storedNote(.init(kind: .assistantStoredImage, text: part.content)))
            default:
                throw Failure.unsupportedPart
            }
        }
        preserveUnplacedBody(record.content, textParts: textParts, pieces: &pieces)
        return pieces
    }

    /// - Input: Saved system record and its dialogue-bearing parts.
    /// - Output: Historical data pieces, not new harness instructions.
    /// - What: Preserve old system content and unknown text without promoting its authority.
    /// - Dependencies: preserveUnplacedBody, Wire.HistoricalPiece.
    private static func systemPieces(record: MessageRecord,
                                     parts: [MessagePartRecord]) throws -> [Wire.HistoricalPiece] {
        var pieces = [Wire.HistoricalPiece]()
        var textParts = [String]()
        for part in parts {
            switch part.type {
            case "text":
                if let content = part.content {
                    pieces.append(.content(.init(content)))
                    textParts.append(content)
                } else { pieces.append(.storedNote(.init(kind: .unknownText, text: nil))) }
            default:
                throw Failure.unsupportedPart
            }
        }
        preserveUnplacedBody(record.content, textParts: textParts, pieces: &pieces)
        return pieces
    }

    /// - Input: Saved body, extracted exact text parts and mutable piece list.
    /// - Output: Adds unresolved body evidence only when it is not already represented.
    /// - What: Keep unmatched legacy body content without introducing a duplicate provider reply.
    /// - Dependencies: equalBytes, Wire.StoredNote.
    private static func preserveUnplacedBody(_ body: String, textParts: [String],
                                              pieces: inout [Wire.HistoricalPiece]) {
        if pieces.isEmpty {
            pieces.append(.content(.init(body)))
            return
        }
        // Current production duplicates the final answer in body + timeline.
        // Exact bytes only: never trim, strip tool protocol, or normalize.
        if body.isEmpty || textParts.last.map({ equalBytes($0, body) }) == true {
            return
        }
        let combined = textParts.reduce(into: Data()) { $0.append(contentsOf: $1.utf8) }
        if combined == Data(body.utf8) { return }
        // Unknown relative position or differing raw representation, e.g.
        // a legacy raw tool block versus the rendered timeline. Archive as
        // data, not an additional provider reply or human instruction.
        pieces.append(.storedNote(.init(kind: .unplacedRowBody, text: body)))
    }

    /// - Input: Optional exact saved MIME/base64 image string.
    /// - Output: Validated typed image part or nil.
    /// - What: Reconstruct only a recognized, valid stored image without fetching files.
    /// - Dependencies: Data(base64Encoded:), MessagePartsBuilder.dataURL.
    private static func imagePart(_ content: String?) -> Wire.Part? {
        guard let content, let delimiter = content.firstIndex(of: "|") else { return nil }
        let mime = String(content[..<delimiter])
        let base64 = String(content[content.index(after: delimiter)...])
        guard mime.hasPrefix("image/"), mime.utf8.dropFirst(6).allSatisfy({ byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || [43, 45, 46].contains(byte)
        }), mime.utf8.count > 6,
              !base64.isEmpty, Data(base64Encoded: base64) != nil else { return nil }
        return .imageURL(MessagePartsBuilder.dataURL(mimeType: mime, base64: base64))
    }

    private struct Marker: Decodable { let wasInterrupted: Bool? }

    /// - Input: Saved metadata attached to the assistant record.
    /// - Output: True only for the explicit stored interruption marker.
    /// - What: Read typed interruption without guessing from prose or status captions.
    /// - Dependencies: JSONDecoder, Marker.
    private static func interruption(_ record: MessageRecord) -> Bool {
        // A positive typed persisted marker is all that is known. Do not
        // reuse lossy display conversion or log unparseable metadata.
        guard let metadata = record.metadata,
            let marker = try? JSONDecoder().decode(Marker.self, from: Data(metadata.utf8)) else { return false }
        return marker.wasInterrupted == true
    }

    /// - Input: Candidate persisted ID text.
    /// - Output: Whether it is nonempty and NUL-free.
    /// - What: Reject malformed identities before using them as row keys.
    /// - Dependencies: String.utf8.
    private static func validID(_ string: String) -> Bool {
        !string.isEmpty && !string.utf8.contains(0)
    }

    /// - Input: Two captured identifier/content strings.
    /// - Output: True only for exact matching UTF-8 byte sequences.
    /// - What: Avoid Swift canonical-equivalence merging of distinct stored values.
    /// - Dependencies: String.utf8.elementsEqual.
    private static func equalBytes(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }
}
