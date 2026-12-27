import Foundation

/// Bounded read-only presentation of the existing routing journal. Recorded
/// node roles and assignment IDs are not independent proof of work or review.
package enum RoutingJournalTimelinePresentation {
    package enum Outcome: Equatable, Sendable {
        case completionRecorded
        case errorRecorded
        case noTerminalRecord
    }

    package struct Row: Identifiable, Equatable, Sendable {
        // Presentation ordinal remains distinct even for duplicate recorded IDs.
        package let id: Int
        package let recordedNodeID: String?
        package let role: ModelRole
        package let providerID: String?
        package let modelID: String?
        package let startUTC: String?
        package let finishUTC: String?
        package let recordedIntervalSeconds: Double?
        package let outcome: Outcome
        package let inputTokens: Int?
        package let outputTokens: Int?
        package let errorReason: String?
        package let reasonOmitted: Bool
        /// Already-recorded numeric cache facts only, never response text or an attempt tally.
        package let recordedCacheEvents: [RecordedRouteCacheEvent]
    }

    /// A narrowly projected route record for a chronology. It contains no
    /// assignment, provider output, error body, usage or tool/input material.
    package struct ChronologyRecord: Equatable, Sendable {
        package let recordedNodeID: String?
        package let role: ModelRole
        package let startUTC: String?
        package let finishUTC: String?
        package let outcome: Outcome
        package let recordedIntervalSeconds: Double?
        /// Sort keys from the same validated timestamps; recorded route fractions remain visible.
        package let startInstant: Date?
        package let finishInstant: Date?

        init(recordedNodeID: String?, role: ModelRole, startUTC: String?, finishUTC: String?, outcome: Outcome,
             recordedIntervalSeconds: Double?, startInstant: Date?, finishInstant: Date?) {
            self.recordedNodeID = recordedNodeID
            self.role = role
            self.startUTC = startUTC
            self.finishUTC = finishUTC
            self.outcome = outcome
            self.recordedIntervalSeconds = recordedIntervalSeconds
            self.startInstant = startInstant
            self.finishInstant = finishInstant
        }
    }

    package struct ChronologySnapshot: Equatable, Sendable {
        package let sessionID: String
        package let records: [ChronologyRecord]
        package let omittedOlderSuppliedRecords: Bool
    }

    /// - Input: the selected exact chat and its already supplied routing journal.
    /// - Output: at most 50 of its recorded metadata entries, in recorded order.
    /// - What: no new storage or content access; only error presence marks an error.
    /// - Dependencies: existing exact owner, UUID and UTC validation.
    package static func chronologySnapshot(sessionID: String, entries: [TurnRouteJournalEntry]) -> ChronologySnapshot {
        guard !sessionID.isEmpty else {
            return .init(sessionID: sessionID, records: [], omittedOlderSuppliedRecords: false)
        }
        let selected = Array(entries.indices.reversed().lazy.filter {
            belongs(entries[$0], to: sessionID)
        }.prefix(51))
        let records = selected.prefix(50).reversed().map { index in
            let entry = entries[index]
            let outcome: Outcome = entry.error != nil ? .errorRecorded
                : entry.finishedAt != nil ? .completionRecorded : .noTerminalRecord
            let start = utc(entry.startedAt)
            let finish = entry.finishedAt.flatMap(utc)
            return ChronologyRecord(recordedNodeID: recordedNodeID(entry.id), role: entry.role,
                startUTC: start, finishUTC: finish, outcome: outcome,
                recordedIntervalSeconds: recordedInterval(entry, startUTC: start, finishUTC: finish),
                startInstant: start == nil ? nil : entry.startedAt,
                finishInstant: finish == nil ? nil : entry.finishedAt)
        }
        return .init(sessionID: sessionID, records: records, omittedOlderSuppliedRecords: selected.count > 50)
    }

    /// - Input: selected chat ID and already supplied local routing journal.
    /// - Output: exact selected-chat count, even with stale/mixed entries.
    /// - What: never queries storage, never treats a missing owner as this chat.
    /// - Dependencies: byte-exact persisted owner.
    package static func count(sessionID: String?, entries: [TurnRouteJournalEntry]) -> Int {
        guard let sessionID, !sessionID.isEmpty else { return 0 }
        return entries.reduce(0) { count, entry in count + (belongs(entry, to: sessionID) ? 1 : 0) }
    }

    /// - Input: selected chat ID and already supplied routing journal in recorded order.
    /// - Output: bounded metadata rows, preserving arrival order and duplicate record IDs.
    /// - What: no result, raw response text, input artifact or model parameter is projected.
    ///   Only bounded numeric observations from uniquely attributable stored response events.
    /// - Dependencies: exact owner, stored dates/outcomes and established error redaction.
    package static func rows(sessionID: String?, entries: [TurnRouteJournalEntry]) -> [Row] {
        guard let sessionID, !sessionID.isEmpty else { return [] }
        var positions: [Int] = []
        // The durable journal itself keeps 50 entries. Cap a malformed larger
        // snapshot to its latest entries, then preserve their recorded order.
        for index in entries.indices.reversed() where belongs(entries[index], to: sessionID) {
            positions.append(index)
            if positions.count == 50 { break }
        }
        let cache = RecordedRouteCacheUsageProjection.rows(entries: entries, positions: positions, sessionID: sessionID)
        return positions.reversed().map { row(entries[$0], ordinal: $0, cache: cache[$0] ?? []) }
    }

    /// - Input: stored journal record and selected exact chat ID.
    /// - Output: true only for the same persisted owner bytes.
    /// - What: a canonical-equivalent Unicode alias is not permission to display.
    /// - Dependencies: String.UTF8View.
    private static func belongs(_ entry: TurnRouteJournalEntry, to sessionID: String) -> Bool {
        entry.sessionID?.utf8.elementsEqual(sessionID.utf8) == true
    }

    /// - Input: one selected stored record and its original position.
    /// - Output: passive printable metadata with explicit uncertain values.
    /// - What: records terminal/error status, not success of an external task.
    /// - Dependencies: recorded dates, outcome and bounded error display.
    private static func row(_ entry: TurnRouteJournalEntry, ordinal: Int, cache: [RecordedRouteCacheEvent]) -> Row {
        let start = utc(entry.startedAt)
        let finish = entry.finishedAt.flatMap(utc)
        let elapsed = recordedInterval(entry, startUTC: start, finishUTC: finish)
        let reason = boundedReason(entry.error)
        let outcome: Outcome = entry.error != nil ? .errorRecorded
            : entry.finishedAt != nil ? .completionRecorded : .noTerminalRecord
        return Row(id: ordinal, recordedNodeID: recordedNodeID(entry.id), role: entry.role,
            providerID: identifier(entry.assignment.providerID), modelID: identifier(entry.assignment.modelID),
            startUTC: start, finishUTC: finish, recordedIntervalSeconds: elapsed,
            outcome: outcome, inputTokens: validCount(entry.usage?.inputTokens),
            outputTokens: validCount(entry.usage?.outputTokens),
            errorReason: reason.text, reasonOmitted: reason.omitted, recordedCacheEvents: cache)
    }

    /// - Input: the already recorded nonnegative interval between two validated dates.
    /// - Output: a round-trippable number of seconds or nil for unknown/invalid.
    /// - What: keep at least three fractional digits for ordinary decimal values
    ///   without rounding a positive interval to zero or merging distinct values.
    /// - Dependencies: locale-independent Swift Double decimal representation.
    package static func recordedIntervalDisplay(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        if seconds == 0 { return "0.000 s" }
        let exact = String(seconds)
        if exact.contains("e") || exact.contains("E") { return exact + " s" }
        guard let point = exact.firstIndex(of: ".") else { return exact + ".000 s" }
        let fractionCount = exact.distance(from: exact.index(after: point), to: exact.endIndex)
        return exact + String(repeating: "0", count: max(0, 3 - fractionCount)) + " s"
    }

    /// - Input: stored start/end and their already validated UTC labels.
    /// - Output: finite, nonnegative interval or unknown.
    /// - What: chronology and route detail use the same recorded dates; no clock or inferred duration.
    /// - Dependencies: Date.timeIntervalSince and existing UTC validation.
    private static func recordedInterval(_ entry: TurnRouteJournalEntry, startUTC: String?, finishUTC: String?) -> Double? {
        guard startUTC != nil, finishUTC != nil, let finish = entry.finishedAt else { return nil }
        let interval = finish.timeIntervalSince(entry.startedAt)
        return interval.isFinite && interval >= 0 ? interval : nil
    }

    /// - Input: the recorded node ID created by TurnRouteRunner.
    /// - Output: original ASCII UUID spelling or unknown.
    /// - What: displays a record identifier, not a turn/retry ID or proof of a call;
    ///   malformed arbitrary text never enters the passive timeline.
    /// - Dependencies: Foundation UUID and bounded UTF-8 validation.
    private static func recordedNodeID(_ id: String) -> String? {
        guard id.utf8.prefix(37).count == 36,
              id.utf8.allSatisfy({ $0 < 128 }),
              let parsed = UUID(uuidString: id),
              parsed.uuidString.lowercased() == id.lowercased() else { return nil }
        return id
    }

    /// - Input: stored date. - Output: ISO 8601 UTC or unknown.
    /// - What: preserves recorded route fractions; no substitute wall clock or fabricated precision.
    /// - Dependencies: existing exact UTC projection for recorded Date values.
    private static func utc(_ date: Date) -> String? {
        MessageSendMetadataDisplay(sentAt: date).utcTime
    }

    /// - Input: stored identifier. - Output: bounded printable ID or unknown.
    /// - What: does not expose stored request parameters or infer current provider names.
    /// - Dependencies: UTF8 and control-character checks.
    private static func identifier(_ id: String) -> String? {
        guard !id.isEmpty, id.utf8.count <= 256,
              !id.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return SecretRedactor.redact(id)
    }

    /// - Input: recorded optional token usage. - Output: nonnegative count or unknown.
    /// - What: missing/invalid counts do not become zero.
    /// - Dependencies: optional scalar.
    private static func validCount(_ value: Int?) -> Int? {
        value.flatMap { $0 >= 0 ? $0 : nil }
    }

    /// - Input: selected stored error reason, if any.
    /// - Output: bounded redacted reason plus explicit omission indicator.
    /// - What: never displays oversized payloads or unsanitized help text.
    /// - Dependencies: existing SecretRedactor.
    private static func boundedReason(_ error: String?) -> (text: String?, omitted: Bool) {
        guard let error, !error.isEmpty else { return (nil, false) }
        guard error.utf8.count <= 4_096 else { return (nil, true) }
        let redacted = SecretRedactor.redact(error)
        guard redacted.count > 512 else { return (redacted, false) }
        return (String(redacted.prefix(512)) + "…", true)
    }
}
