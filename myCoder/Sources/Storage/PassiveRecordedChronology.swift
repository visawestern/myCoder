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
        fileprivate let routeInstant: Date?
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
            events.append(Event(id: events.count, utc: route.startUTC, record: .routeStart(route),
                routeInstant: route.startInstant))
            if route.outcome != .noTerminalRecord {
                events.append(Event(id: events.count, utc: route.finishUTC, record: .routeOutcome(route),
                    routeInstant: route.finishInstant))
            }
        }
        for file in journal.rows.prefix(50).reversed() {
            events.append(Event(id: events.count, utc: file.recordedUTC, record: .fileOperation(file),
                routeInstant: nil))
        }
        dated = events.filter { $0.utc != nil }.sorted(by: Self.recordedTimeOrder)
        undated = events.filter { $0.utc == nil }
        hasLimitedOrOmittedRecords = journal.hasEarlierRecords || journal.hasOmittedPaths
            || journal.rows.count > 50 || routes.omittedOlderSuppliedRecords || routes.records.count > 50
    }

    /// - Input: two events with canonical UTC labels (route labels may contain recorded fractions).
    /// - Output: stable display order, using exact instants only between routes in the same second.
    /// - What: compare the UTC second before the fractional suffix; never assign file rows a fractional instant.
    /// - Dependencies: validated UTC strings, precision-known route instants and the original ordinal.
    private static func recordedTimeOrder(_ left: Event, _ right: Event) -> Bool {
        // Sorting the labels directly would place .125Z before Z in the same second.
        let leftSecond = (left.utc ?? "").prefix(19), rightSecond = (right.utc ?? "").prefix(19)
        if leftSecond != rightSecond { return leftSecond < rightSecond }
        switch (left.routeInstant, right.routeInstant) {
        case let (leftTime?, rightTime?) where leftTime != rightTime:
            return leftTime < rightTime
        case (_?, nil):
            return true
        case (nil, _?):
            return false
        default:
            return left.id < right.id
        }
    }
}
