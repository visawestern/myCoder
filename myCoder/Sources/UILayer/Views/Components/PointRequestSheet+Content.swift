import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension PointRequestSheet {
    private var history: [PointTaskEvent] { details?.events ?? [] }

    var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            let mode = snapshot.mode == .orchestrator
                ? AppLocalization.string(.locContextModeOrchestrator, language: language)
                : AppLocalization.string(.locPointContext, language: language)
            Text(verbatim: mode + " · " + PointRecordedDisplay.preparationTime(snapshot.recordedAt, language: language))
                .foregroundStyle(.secondary)
            Text(verbatim: PointRecordedDisplay.text(message.content, language: language)).font(.headline)
            references
            Divider()
            Text(PointCopy.current.localized(language)).fontWeight(.semibold)
            let verified = details?.verifiedSources ?? []
            if verified.isEmpty && details?.references.isEmpty != false {
                Text(PointCopy.unknown.localized(language)).foregroundStyle(.secondary)
            }
            memoryReferences
            guideReferences
            ForEach(verified) { source in eventLine(source) }
            if verified.count < snapshot.sources.count {
                Text(verbatim: PointCopy.omitted.localized(language) + " · " + String(snapshot.sources.count - verified.count))
                    .foregroundStyle(.secondary)
            }
            Text(PointCopy.selected.localized(language)).fontWeight(.semibold)
            if snapshot.materials.isEmpty { Text(PointCopy.unknown.localized(language)).foregroundStyle(.secondary) }
            ForEach(Array(snapshot.materials.enumerated()), id: \.offset) { _, material in
                HStack {
                    Text(verbatim: PointRecordedDisplay.materialLabel(material.label, language: language))
                    Spacer()
                    Text(status(material.status)).foregroundStyle(.secondary)
                }
            }
            if let omissions = PointRecordedDisplay.preparationOmissions(snapshot.omitted, language: language) {
                Text(verbatim: omissions)
            }
            Divider()
            let response = Message(id: snapshot.assistantID, role: .assistant, content: "",
                                   recordedLocalPreparationAttempts: details?.preparations)
            RecordedLocalPreparationDetailsContent(attempts: details?.preparations,
                language: language, textSecondary: palette.textSecondary)
            RecordedAPIAttemptDetails(message: response, language: language, textSecondary: palette.textSecondary)
        }.textSelection(.enabled)
    }

    private var references: some View {
        VStack(alignment: .leading, spacing: 3) {
            let model = [message.sendInfo?.providerID, message.sendInfo?.modelID].map { value in
                value.map(PointTaskEvent.excerpt).flatMap { $0.isEmpty ? nil : $0 } ?? PointCopy.unknown.localized(language)
            }
            Text(verbatim: PointCopy.model.localized(language) + " · " + model.joined(separator: " / "))
            Text(verbatim: PointCopy.input.localized(language) + " · "
                + PointRecordedDisplay.identifier(snapshot.requestID, language: language))
            Text(verbatim: PointCopy.source.localized(language) + " · "
                + PointRecordedDisplay.identifier(snapshot.userID, language: language))
            Text(verbatim: PointCopy.assistantRow.localized(language) + " · "
                + PointRecordedDisplay.identifier(snapshot.assistantID, language: language))
        }.font(.caption).foregroundStyle(.secondary)
    }

    var memory: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: PointRecordedDisplay.text(history.first(where: { $0.kind == .request })?.detail, language: language))
                .font(.headline)
            Text(PointCopy.author.localized(language)).foregroundStyle(.secondary)
            ForEach(history) { item in
                Divider()
                eventLine(item).id(item.id)
            }
            Divider()
            Text(PointCopy.files.localized(language)).fontWeight(.semibold)
            if let journal = details?.files {
                if !appState.serverConnected && PassiveRecordedFileRevision.canCompare(journal) {
                    PassiveRecordedRevisionControl(journal: journal, labels: .init(language), palette: palette) {
                        isDeliveredCurrent && !appState.serverConnected && details?.files == journal
                    }
                }
                RecordedFileJournalContent(rows: journal.rows, hasEarlierRecords: journal.hasEarlierRecords,
                    hasOmittedPaths: false, language: language, palette: palette)
                if journal.hasOmittedPaths {
                    Text(PointCopy.journalIncomplete.localized(language)).foregroundStyle(.secondary).font(.caption)
                }
            } else {
                Text(PointCopy.unknown.localized(language)).foregroundStyle(.secondary)
            }
        }.textSelection(.enabled)
    }

    var timeline: some View {
        let projection = PointTimeline.project(details)
        let attemptHeadings = PointTimeline.attemptHeadings(details?.preparations, language: language)
        return VStack(alignment: .leading, spacing: 11) {
            Text(PointCopy.timeline.localized(language)).font(.headline)
            ForEach(Array(projection.dated.enumerated()), id: \.element.id) { index, entry in
                if let interval = projection.interval(before: index) {
                    Text(verbatim: PointCopy.waiting.localized(language) + " · " + interval)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let event = entry.event {
                    eventLine(event).id(event.id)
                } else if let file = entry.file {
                    timelineFile(file, hasTimestamp: true)
                } else if let attempt = entry.attempt {
                    Text(verbatim: attemptHeadings[attempt.id] ?? attempt.id.uuidString)
                    Text(verbatim: stamp(attempt.startedAt) + " → " + stamp(attempt.finishedAt))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
            }
            if !projection.undatedFiles.isEmpty {
                Text(LocalizationRuntime.t("Records without a known timestamp", language: language))
                    .fontWeight(.semibold)
                ForEach(projection.undatedFiles) { file in
                    timelineFile(file, hasTimestamp: false)
                    Divider()
                }
            }
            if let journal = details?.files, journal.hasEarlierRecords || journal.hasOmittedPaths {
                Text(PointCopy.journalIncomplete.localized(language)).foregroundStyle(.secondary).font(.caption)
            }
        }.textSelection(.enabled)
    }

    /// - Input: a recorded file row and whether its timestamp was usable.
    /// - Output: its literal journal timestamp (second precision) or an unknown value.
    /// - What: no synthetic time or implication that the file changed at the journal time.
    /// - Dependencies: existing file-journal labels and selected appearance.
    private func timelineFile(_ file: PassiveRecordedFileJournal.Row, hasTimestamp: Bool) -> some View {
        let labels = PassiveRecordedFileLabels(language)
        let facts = RecordedFileJournalRowLabels(row: file, language: language)
        let time = hasTimestamp ? facts.time : LocalizationRuntime.t("Journal entry created (UTC)", language: language)
            + ": " + PointCopy.unknown.localized(language)
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: labels.caption(file) + " · " + file.displayPath).fontWeight(.medium)
            Text(verbatim: time + " · " + facts.operation + " · #" + String(file.id))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var review: some View {
        let rows = PointTaskReview.rows(history)
        return VStack(alignment: .leading, spacing: 14) {
            Text(PointCopy.verification.localized(language)).font(.headline)
            if let response = history.first(where: { $0.kind == .statement }) { eventLine(response) }
            if snapshot.mode == .orchestrator { guideReferences }
            if rows.isEmpty { Text(PointCopy.unverified.localized(language)).foregroundStyle(.secondary) }
            ForEach(rows) { row in
                Divider()
                Text(verbatim: PointRecordedDisplay.text(row.requirement.detail, language: language)).fontWeight(.semibold)
                if let observation = row.evidence {
                    Label(PointCopy.event(observation.kind, language: language), systemImage: observation.kind == .observed
                          ? "checkmark.circle" : "exclamationmark.triangle")
                        .foregroundStyle(observation.kind == .observed ? Color.green : Color.orange)
                    Text(verbatim: PointRecordedDisplay.text(observation.detail, language: language))
                    Button(PointCopy.see.localized(language)) {
                        page = .notes
                        focus = nil
                        Task { @MainActor in
                            await Task.yield()
                            focus = observation.id
                        }
                    }
                    .buttonStyle(.link)
                    Text(verbatim: stamp(observation.occurredAt) + " · " + observation.id.uuidString.prefix(8))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Label(PointCopy.unverified.localized(language), systemImage: "questionmark.circle").foregroundStyle(.secondary)
                }
            }
        }
    }

    /// - Input: one persisted, scoped observation.
    /// - Output: recorded attribution, time, detail and source.
    /// - What: display the provenance rather than parsing status from model text.
    /// - Dependencies: typed kind and UTC formatter.
    private func eventLine(_ event: PointTaskEvent) -> some View {
        let localNote = event.sourceID.utf8.elementsEqual("local".utf8)
            && ![PointTaskEvent.Kind.request, .statement, .interrupted].contains(event.kind)
        let author = localNote ? PointCopy.local.localized(language)
            : PointRecordedDisplay.identifier(event.sourceID, language: language)
        let reference = event.reference.map { " → " + $0.uuidString.prefix(8) } ?? ""
        return VStack(alignment: .leading, spacing: 4) {
            Text(PointCopy.event(event.kind, language: language)).fontWeight(.medium)
            Text(verbatim: PointRecordedDisplay.text(event.detail, language: language))
            Text(verbatim: stamp(event.occurredAt) + " · " + author + " · " + event.id.uuidString.prefix(8) + reference)
                .font(.caption).foregroundStyle(.secondary)
            if event.recordedAt != event.occurredAt {
                Text(verbatim: PointCopy.captured.localized(language) + " · " + stamp(event.recordedAt))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// - Input: a stored instant.
    /// - Output: ISO 8601 UTC or an explicit unknown for an unsupported instant.
    /// - What: retain the stored precision without inventing fractional digits.
    /// - Dependencies: recorded metadata formatter, selected language.
    private func stamp(_ date: Date) -> String {
        PointTimeline.timestamp(date, language: language)
    }

    /// - Input: actual observed material delta.
    /// - Output: localized label.
    /// - What: missing material remains distinct from an updated source.
    /// - Dependencies: PointCopy.
    private func status(_ value: PointRequestSnapshot.Material.Status) -> String {
        switch value {
        case .added: PointCopy.added.localized(language)
        case .changed: PointCopy.changed.localized(language)
        case .missing: PointCopy.missing.localized(language)
        case .unchanged: PointCopy.unchanged.localized(language)
        }
    }
}

/// A final display boundary, even for restored snapshot metadata. The
/// original request/record stays unchanged; an unsafe ID is not relabelled.
enum PointRecordedDisplay {
    /// - Input: the saved local preparation observation time and interface language.
    /// - Output: explicit UTC observation label, never a dispatch timestamp.
    /// - What: share exact stored-time rendering and preserve unknown values.
    /// - Dependencies: PointTimeline timestamp and PointCopy.
    static func preparationTime(_ date: Date, language: AppLanguage) -> String {
        PointCopy.preparationTime.localized(language) + ": " + PointTimeline.timestamp(date, language: language)
    }

    /// - Input: the existing generic recorded omission count and interface language.
    /// - Output: bounded meaning of a positive count, not a total material claim.
    /// - What: do not infer a complete path or material inventory from this field.
    /// - Dependencies: existing snapshot count and PointCopy.
    static func preparationOmissions(_ count: Int, language: AppLanguage) -> String? {
        guard count > 0 else { return nil }
        return PointCopy.preparationOmissions.localized(language) + ": " + String(count)
    }

    /// - Input: optional restored text and display language.
    /// - Output: bounded redacted excerpt or explicit unknown.
    /// - What: never show a credential-bearing line from stored metadata.
    /// - Dependencies: PointTaskEvent.excerpt and PointCopy.
    static func text(_ raw: String?, language: AppLanguage) -> String {
        guard let raw else { return PointCopy.unknown.localized(language) }
        let safe = PointTaskEvent.excerpt(raw)
        return safe.isEmpty ? PointCopy.unknown.localized(language) : safe
    }

    /// - Input: stored literal identifier and display language.
    /// - Output: the exact safe bytes or explicit unknown.
    /// - What: redaction or truncation cannot be mistaken for a different ID.
    /// - Dependencies: bounded excerpt and byte equality.
    static func identifier(_ raw: String, language: AppLanguage) -> String {
        let safe = PointTaskEvent.excerpt(raw)
        guard !safe.isEmpty, safe.utf8.elementsEqual(raw.utf8) else { return PointCopy.unknown.localized(language) }
        return raw
    }

    /// - Input: one saved material's title, independent of its status.
    /// - Output: a bounded safe local title or unknown.
    /// - What: only localized known material titles, preserving order and status.
    /// - Dependencies: existing bounded excerpt and PointCopy title.
    static func materialLabel(_ raw: String, language: AppLanguage) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible: String
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("file://") {
            // Imported labels must not disclose an absolute directory. No
            // URL resolution, path lookup or filesystem access is involved.
            guard let basename = trimmed.split(separator: "/").last,
                  basename != ".", basename != "..", basename != "file:" else {
                return PointCopy.unknown.localized(language)
            }
            visible = String(basename)
        } else {
            visible = raw
        }
        let safe = PointTaskEvent.excerpt(visible)
        guard !safe.isEmpty else { return PointCopy.unknown.localized(language) }
        return PointCopy.title(safe, language: language)
    }
}

struct PointTimeline: Identifiable {
    let id: String
    let date: Date
    var event: PointTaskEvent?
    var file: PassiveRecordedFileJournal.Row?
    var attempt: RecordedAPIAttempt?

    /// - Input: one typed stored instant and display language.
    /// - Output: UTC at stored precision, or an honest unknown.
    /// - What: shares presentation with recorded send metadata; no clock sampling.
    /// - Dependencies: MessageSendMetadataDisplay and PointCopy.
    static func timestamp(_ date: Date, language: AppLanguage) -> String {
        MessageSendMetadataDisplay(sentAt: date).utcTime ?? PointCopy.unknown.localized(language)
    }

    /// - Input: the same request-owned preparations as the overview.
    /// - Output: one unambiguous localized attempt title per unique attempt ID.
    /// - What: reuse transport outcomes and ordinals without inferring task success.
    /// - Dependencies: RecordedAPIAttemptLabels.
    static func attemptHeadings(_ preparations: RecordedLocalPreparationAttempts?, language: AppLanguage) -> [UUID: String] {
        let message = Message(role: .assistant, content: "", recordedLocalPreparationAttempts: preparations)
        let labels = RecordedAPIAttemptLabels(message: message, language: language)
        return Dictionary(grouping: labels.rows, by: \.id).compactMapValues { entries in
            guard entries.count == 1, let row = entries.first else { return nil }
            return labels.title + " · " + row.title + " · " + row.id.uuidString
        }
    }

    struct Projection {
        let dated: [PointTimeline]
        let undatedFiles: [PassiveRecordedFileJournal.Row]

        /// - Input: the dated row's position.
        /// - Output: exact elapsed time since the previous dated row, if present.
        /// - What: do not round a positive gap to zero or assign a gap to an undated entry.
        /// - Dependencies: existing recorded interval formatter.
        func interval(before index: Int) -> String? {
            guard index > 0, dated.indices.contains(index) else { return nil }
            return RoutingJournalTimelinePresentation.recordedIntervalDisplay(
                dated[index].date.timeIntervalSince(dated[index - 1].date))
        }
    }

    /// - Input: the single request's already loaded evidence.
    /// - Output: chronological dated rows and file records without a usable timestamp.
    /// - What: retain undated files without interleaving them with known events or inventing a time.
    /// - Dependencies: PointTaskDetails and the stored file-journal timestamp.
    static func project(_ details: PointTaskDetails?) -> Projection {
        guard let details else { return .init(dated: [], undatedFiles: []) }
        var dated = details.events.map { Self(id: $0.id.uuidString, date: $0.occurredAt, event: $0) }
        var undated: [PassiveRecordedFileJournal.Row] = []
        let formatter = ISO8601DateFormatter()
        for file in details.files?.rows ?? [] {
            if let time = file.recordedUTC, let date = formatter.date(from: time) {
                dated.append(.init(id: "file-\(file.id)", date: date, file: file))
            } else {
                undated.append(file)
            }
        }
        for preparation in details.preparations?.observations ?? [] {
            for attempt in preparation.apiAttempts ?? [] {
                let id = "attempt-\(preparation.ordinal)-\(attempt.ordinal)-\(attempt.id.uuidString)"
                dated.append(.init(id: id, date: attempt.startedAt, attempt: attempt))
            }
        }
        return .init(dated: dated.sorted { $0.date < $1.date }, undatedFiles: undated)
    }
}
