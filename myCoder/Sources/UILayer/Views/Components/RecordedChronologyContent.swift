import SwiftUI
import MyCoderCore
import MyCoderStorage

/// The actual passive chronology content. The selected file-journal view
/// supplies both authorized snapshots; this leaf has no storage or actions.
package struct RecordedChronologyContent: View {
    package let chronology: PassiveRecordedChronology
    package let language: AppLanguage
    package let palette: RecordedFileJournalPalette

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            caption("Route and file records were captured separately for this chat. File records only have second precision, so their order relative to route events in that second is unknown. The timeline does not prove cause, actor or success.")
            caption("At most 50 supplied route records and 50 recorded file operations are included.")
            if chronology.dated.isEmpty && chronology.undated.isEmpty {
                caption("No dated or undated records supplied")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(chronology.dated) { event in
                            RecordedChronologyEventRow(event: event, language: language, palette: palette)
                        }
                        if !chronology.undated.isEmpty {
                            caption("Records without a known timestamp")
                            ForEach(chronology.undated) { event in
                                RecordedChronologyEventRow(event: event, language: language, palette: palette)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
            }
            if chronology.hasLimitedOrOmittedRecords {
                caption("Some recorded entries are limited or omitted")
            }
        }
    }

    /// - Input: a fixed localized label. - Output: wrapped explanatory text.
    /// - What: does not format or disclose raw records. - Dependencies: explicit language and palette.
    private func caption(_ key: String) -> some View {
        Text(verbatim: LocalizationRuntime.t(key, language: language))
            .interfaceFont(size: 9)
            .foregroundColor(palette.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

package struct RecordedChronologyRouteLabels: Equatable {
    package let heading: String
    package let role: String
    package let time: String
    package let node: String
    package let interval: String?
    package let note: String?

    package init(route: RoutingJournalTimelinePresentation.ChronologyRecord, terminal: Bool,
                 language: AppLanguage) {
        let unknown = LocalizationRuntime.t(AppLocalizationKey.locSkillCatalogNotRecorded.rawValue, language: language)
        let outcome: String
        switch route.outcome {
        case .completionRecorded: outcome = "Route completion recorded"
        case .errorRecorded: outcome = "Route error recorded"
        case .noTerminalRecord: outcome = "No terminal route record"
        }
        heading = LocalizationRuntime.t(terminal ? outcome : "Recorded route start", language: language)
        role = LocalizationRuntime.t(route.role.displayName, language: language)
        let timeKey = terminal ? "Recorded end (UTC)" : "Recorded start (UTC)"
        time = LocalizationRuntime.t(timeKey, language: language) + ": "
            + ((terminal ? route.finishUTC : route.startUTC) ?? unknown)
        node = LocalizationRuntime.t("Recorded route node ID", language: language) + ": "
            + (route.recordedNodeID ?? unknown)
        interval = terminal ? LocalizationRuntime.t("Recorded wall interval", language: language) + ": "
            + (RoutingJournalTimelinePresentation.recordedIntervalDisplay(route.recordedIntervalSeconds) ?? unknown) : nil
        note = !terminal && route.outcome == .noTerminalRecord
            ? LocalizationRuntime.t(outcome, language: language) : nil
    }
}

package struct RecordedChronologyEventRow: View {
    package let event: PassiveRecordedChronology.Event
    package let language: AppLanguage
    package let palette: RecordedFileJournalPalette

    package var body: some View {
        switch event.record {
        case .routeStart(let route):
            routeRow(route, terminal: false)
        case .routeOutcome(let route):
            routeRow(route, terminal: true)
        case .fileOperation(let file):
            RecordedFileJournalRow(row: file, language: language, palette: palette)
        }
    }

    /// - Input: one recorded route snapshot and selected timestamp kind.
    /// - Output: literal role, record ID, timestamp and recorded outcome label.
    /// - What: no claim that the recorded role performed or verified work.
    /// - Dependencies: explicit localized labels.
    private func routeRow(_ route: RoutingJournalTimelinePresentation.ChronologyRecord,
                          terminal: Bool) -> some View {
        let labels = RecordedChronologyRouteLabels(route: route, terminal: terminal, language: language)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: labels.heading)
                .foregroundColor(palette.textPrimary)
            Text(verbatim: labels.role)
                .foregroundColor(palette.textSecondary)
            Text(verbatim: labels.time)
                .foregroundColor(palette.textMuted)
            Text(verbatim: labels.node)
                .foregroundColor(palette.textMuted)
                .lineLimit(1)
            if let interval = labels.interval {
                Text(verbatim: interval)
                    .foregroundColor(palette.textMuted)
            }
            if let note = labels.note {
                Text(verbatim: note)
                    .foregroundColor(palette.textMuted)
            }
        }
        .interfaceFont(size: 9)
    }
}
