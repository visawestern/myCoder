import Foundation

/// Only scalars recorded within one captured event of a uniquely identified
/// saved route node. Neither a provider response ID nor raw text is retained.
package struct RecordedRouteCacheEvent: Equatable, Sendable {
    package let eventNumber: Int
    package let usage: ProviderCacheUsageEvidence
}

/// Read-only projection of already supplied routing journal records. It does
/// not call the journal store, open settings, read another chat, or persist
/// a new report. Node/event identity is not an independently known attempt.
enum RecordedRouteCacheUsageProjection {
    private static let maximumNodeCount = 50
    private static let maximumEventsPerNode = 8
    private static let maximumEventBytes = 16 * 1024
    private static let maximumScanBytes = 256 * 1024

    /// - Input: existing snapshot, selected positions newest first, exact chat.
    /// - Output: bounded, independent numeric evidence by original position.
    /// - What: only a unique valid recorded node of the exact owner can
    ///   contribute. A duplicate UUID anywhere in the supplied snapshot
    ///   disqualifies it (including an equivalent uppercase UUID).
    /// - Dependencies: UUID and bounded existing wire-event projection.
    static func rows(entries: [TurnRouteJournalEntry], positions: [Int],
                     sessionID: String) -> [Int: [RecordedRouteCacheEvent]] {
        // The real durable journal is capped at 50. For oversized supplied
        // snapshots can't establish uniqueness within this bounded preview.
        guard !sessionID.isEmpty, entries.count <= maximumNodeCount else { return [:] }
        var counts: [UUID: Int] = [:]
        for entry in entries {
            if let id = nodeUUID(entry.id) { counts[id, default: 0] += 1 }
        }
        var remainingBytes = maximumScanBytes
        var result: [Int: [RecordedRouteCacheEvent]] = [:]
        for position in positions.prefix(maximumNodeCount) {
            guard remainingBytes > 0 else { break }
            guard entries.indices.contains(position) else { continue }
            let entry = entries[position]
            guard entry.sessionID?.utf8.elementsEqual(sessionID.utf8) == true,
                  let id = nodeUUID(entry.id), counts[id] == 1,
                  let events = entry.rawResponses else { continue }
            let reports = recentReports(events, remainingBytes: &remainingBytes)
            if !reports.isEmpty { result[position] = reports }
        }
        return result
    }

    /// - Input: original captured events in recorded node order and a global byte budget.
    /// - Output: bounded suffix of usable scalar observations with original 1-based ordinals.
    /// - What: newest first for allocation of the shared budget, then restore
    ///   event order. Charge even oversized/rejected event probes; never copy
    ///   raw data, recover a missing ID, deduplicate or add counts.
    /// - Dependencies: CapturedProviderCacheUsageReader and UTF8 prefix.
    private static func recentReports(_ events: [String], remainingBytes: inout Int) -> [RecordedRouteCacheEvent] {
        var result: [RecordedRouteCacheEvent] = []
        for index in events.indices.suffix(maximumEventsPerNode).reversed() {
            guard remainingBytes > 0 else { break }
            let limit = min(remainingBytes, maximumEventBytes)
            let payload = events[index]
            let inspected = payload.utf8.prefix(limit + 1).count
            remainingBytes -= min(inspected, remainingBytes)
            guard inspected <= limit,
                  let report = CapturedProviderCacheUsageReader.recentReports(events: [payload]).first else { continue }
            result.append(.init(eventNumber: index + 1, usage: report.usage))
        }
        return Array(result.reversed())
    }

    /// - Input: existing recorded node identifier.
    /// - Output: strictly formed UUID for ambiguity checking, never a derived identity.
    /// - What: rejects oversized, malformed or non-ASCII labels.
    /// - Dependencies: exact UUID roundtrip.
    private static func nodeUUID(_ label: String) -> UUID? {
        guard label.utf8.prefix(37).count == 36, label.utf8.allSatisfy({ $0 < 128 }),
              let uuid = UUID(uuidString: label), uuid.uuidString.lowercased() == label.lowercased() else { return nil }
        return uuid
    }
}
