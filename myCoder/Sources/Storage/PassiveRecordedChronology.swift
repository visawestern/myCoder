import Foundation
import MyCoderCore

/// One bounded read-only chronology assembled from two already projected
/// snapshots. This is not an atomic execution history or a causal sequence.
package struct PassiveRecordedChronology: Equatable, Sendable {
    package enum Record: Equatable, Sendable {
        case routeStart(RoutingJournalTimelinePresentation.ChronologyRecord)
        case routeOutcome(RoutingJournalTimelinePresentation.ChronologyRecord)
        case fileOperation(PassiveRecordedFileJournal.Row)
    }

    package struct Event: Identifiable, Equatable, Sendable {
        /// Stable display identity; repeated stored IDs stay separate.
        package let id: Int
        package let utc: String?
        package let record: Record
    }

    package let dated: [Event]
    package let undated: [Event]
    package let hasLimitedOrOmittedRecords: Bool

    /// - Input: an exact selected-chat file read and explicitly captured route metadata.
    /// - Output: bounded stored timestamps in ascending order and separate undated records.
    /// - What: refuse byte-distinct route owners; no new recorded events or inferred success.
    /// - Dependencies: validated UTC projections and stable presentation ordinal.
    package init?(journal: PassiveRecordedFileJournal,
                  routes: RoutingJournalTimelinePresentation.ChronologySnapshot) {
        guard journal.scope.sessionID.utf8.elementsEqual(routes.sessionID.utf8) else { return nil }
        var events: [Event] = []
        for route in routes.records.prefix(50) {
            events.append(Event(id: events.count, utc: route.startUTC, record: .routeStart(route)))
            if route.outcome != .noTerminalRecord {
                events.append(Event(id: events.count, utc: route.finishUTC, record: .routeOutcome(route)))
            }
        }
        for file in journal.rows.prefix(50).reversed() {
            events.append(Event(id: events.count, utc: file.recordedUTC, record: .fileOperation(file)))
        }
        // Both source projections use the same canonical ISO-8601 UTC format.
        // Equal timestamps use original display order, not an inferred causality.
        dated = events.filter { $0.utc != nil }.sorted {
            let lhs = $0.utc ?? "", rhs = $1.utc ?? ""
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
        undated = events.filter { $0.utc == nil }
        hasLimitedOrOmittedRecords = journal.hasEarlierRecords || journal.hasOmittedPaths
            || journal.rows.count > 50 || routes.omittedOlderSuppliedRecords || routes.records.count > 50
    }
}
