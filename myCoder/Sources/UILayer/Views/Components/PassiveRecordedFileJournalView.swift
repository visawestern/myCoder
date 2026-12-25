import SwiftUI
import MyCoderStorage

/// Explicit local journal read for the currently selected project/chat only.
/// No automatic query, new connection, file action, or persistent UI setting.
@MainActor
package struct PassiveRecordedFileJournalView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.passiveTextPoolOwnerID) private var sceneID
    @State private var snapshot: PassiveRecordedFileJournal?
    @State private var chronology: PassiveRecordedChronology?
    @State private var snapshotAuthority: PassiveRecordedFileJournalDeliveryAuthority?
    @State private var requestID: UUID?
    @State private var readTask: Task<Void, Never>?
    @State private var attempted = false

    private var scope: PassiveRecordedFileJournalScope? {
        .init(sessionID: appState.selectedSession?.id,
              projectRoot: appState.selectedSession?.directory,
              workspaceRoot: appState.selectedWorkspace?.path)
    }

    private var selectionGeneration: UUID { appState.presentation.projectlessBindingSelectionGeneration }

    private var currentSnapshot: PassiveRecordedFileJournal? {
        let bridge = appState.databaseBridge
        guard let snapshot, let authority = snapshotAuthority,
              authority.matchesOwner(sceneID: sceneID, selectionGeneration: selectionGeneration,
                                     scope: scope, generation: bridge.db.startupReadReceipt,
                                     bridgeIdentity: ObjectIdentifier(bridge)),
              snapshot.scope == authority.scope, snapshot.generation == authority.generation else { return nil }
        return snapshot
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(L.t("Read recorded file journal"), action: readJournal)
                .buttonStyle(HandCursorButtonStyle())
                .interfaceFont(size: 10, weight: .semibold)
                .disabled(sceneID == nil || scope == nil || requestID != nil)
            if requestID != nil {
                Text(L.t("Loading…")).interfaceFont(size: 10)
            } else if let snapshot = currentSnapshot {
                journal(snapshot)
            } else if attempted {
                Text(L.t("Recorded file journal unavailable for this chat"))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
            }
        }
        .onChange(of: scope) { _, _ in reset() }
        .onChange(of: sceneID) { _, _ in reset() }
        .onChange(of: selectionGeneration) { _, _ in reset() }
        .onDisappear { reset() }
    }

    /// - Input: explicit selected-chat read button invocation.
    /// - Output: one bounded local metadata snapshot, only while owner remains current.
    /// - What: does not open a database, inspect files, schedule a tool or change history.
    /// - Dependencies: captured prepared bridge generation and scoped read.
    private func readJournal() {
        reset()
        attempted = true
        let bridge = appState.databaseBridge
        guard let sceneID, let scope, let generation = bridge.db.startupReadReceipt else { return }
        let id = UUID()
        let authority = PassiveRecordedFileJournalDeliveryAuthority(sceneID: sceneID, requestID: id,
            selectionGeneration: selectionGeneration, scope: scope, generation: generation, bridgeIdentity: ObjectIdentifier(bridge))
        // Capture only projected role/time/outcome metadata already supplied
        // to this selected chat's route panel. The SQLite read is independent.
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(
            sessionID: scope.sessionID, entries: appState.modelRouteJournal)
        requestID = id
        readTask = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                try? bridge.db.readPassiveRecordedFileJournal(scope: scope, expectedGeneration: generation) // best-effort: failed read displays unavailable, not empty.
            }.value
            let pending = requestID
            guard !Task.isCancelled, pending == id else { return }
            requestID = nil
            readTask = nil
            let currentBridge = appState.databaseBridge
            guard let result, authority.admits(result, pendingRequestID: pending, sceneID: self.sceneID,
                selectionGeneration: self.selectionGeneration, scope: self.scope, generation: currentBridge.db.startupReadReceipt,
                bridgeIdentity: ObjectIdentifier(currentBridge)) else { return }
            snapshot = result
            chronology = PassiveRecordedChronology(journal: result, routes: routes)
            snapshotAuthority = authority
        }
    }

    /// - Input: selected scope changing or explicit new read.
    /// - Output: no stale local snapshot/task authority.
    /// - What: cancel this view's display only; never mutate stored facts.
    /// - Dependencies: current view-owned state.
    private func reset() {
        readTask?.cancel()
        readTask = nil
        requestID = nil
        snapshot = nil
        chronology = nil
        snapshotAuthority = nil
        attempted = false
    }

    /// - Input: exact current read-only selected journal snapshot.
    /// - Output: factual recorded operation lines with explicit evidence limitations.
    /// - What: no clickable path, executor/revision/publish claims or snapshot content.
    /// - Dependencies: already projected bounded rows and existing scene appearance.
    @ViewBuilder
    private func journal(_ snapshot: PassiveRecordedFileJournal) -> some View {
        let language = LocalizationRuntime.currentLanguage
        let palette = RecordedFileJournalPalette(textPrimary: Color.mimo.textPrimary,
            textSecondary: Color.mimo.textSecondary, textMuted: Color.mimo.textMuted)
        RecordedFileJournalContent(rows: snapshot.rows, hasEarlierRecords: snapshot.hasEarlierRecords,
            hasOmittedPaths: snapshot.hasOmittedPaths, language: language, palette: palette)
        if let chronology {
            DisclosureGroup {
                RecordedChronologyContent(chronology: chronology, language: language, palette: palette)
            } label: {
                Text(verbatim: LocalizationRuntime.t("Recorded chronology", language: language))
                    .interfaceFont(size: 10, weight: .semibold)
            }
        }
    }
}

/// Explicit appearance, so the actual content can mount without AppState or
/// accessing global theme settings.
package struct RecordedFileJournalPalette {
    package let textPrimary: Color
    package let textSecondary: Color
    package let textMuted: Color

    package init(textPrimary: Color, textSecondary: Color, textMuted: Color) {
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
    }
}

/// Exact localized labels of an already projected record; no inferred actor,
/// extra data lookup or mutation of the app's language setting.
package struct RecordedFileJournalRowLabels: Equatable {
    package let operation: String
    package let path: String
    package let time: String
    package let message: String
    package let sourceRole: String
    package let sourceTime: String

    package init(row: PassiveRecordedFileJournal.Row, language: AppLanguage) {
        let key: String
        switch row.operation {
        case .write: key = "Recorded file write"
        case .append: key = "Recorded file append"
        case .edit: key = "Recorded file edit"
        }
        let unknown = LocalizationRuntime.t(AppLocalizationKey.locSkillCatalogNotRecorded.rawValue, language: language)
        operation = LocalizationRuntime.t(key, language: language)
        path = row.displayPath
        time = LocalizationRuntime.t("Recorded operation time (UTC)", language: language) + ": " + (row.recordedUTC ?? unknown)
        message = LocalizationRuntime.t("Recorded same-chat message ID", language: language) + ": " + (row.messageID ?? unknown)
        let role: String
        switch row.sourceRole {
        case .user: role = LocalizationRuntime.t("User message", language: language)
        case .assistant: role = LocalizationRuntime.t("Assistant message", language: language)
        case .system: role = LocalizationRuntime.t("System message", language: language)
        case nil: role = unknown
        }
        sourceRole = LocalizationRuntime.t("Existing stored source message role", language: language) + ": " + role
        sourceTime = LocalizationRuntime.t("Existing stored source message time (UTC)", language: language)
            + ": " + (row.sourceMessageUTC ?? unknown)
    }
}

/// Actual passive metadata rendering of the journal. This leaf has no app
/// state, database, filesystem, navigation or action dependency.
package struct RecordedFileJournalContent: View {
    package let rows: [PassiveRecordedFileJournal.Row]
    package let hasEarlierRecords: Bool
    package let hasOmittedPaths: Bool
    package let language: AppLanguage
    package let palette: RecordedFileJournalPalette

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: LocalizationRuntime.t(
                "Recorded operations are not proof of the current file, actor, commit or publication.", language: language))
                .interfaceFont(size: 9)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            if rows.isEmpty {
                Text(verbatim: LocalizationRuntime.t("No visible recorded file operations", language: language))
                    .interfaceFont(size: 10)
                    .foregroundColor(palette.textMuted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(rows) { row in
                            RecordedFileJournalRow(row: row, language: language, palette: palette)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
            if hasEarlierRecords {
                Text(verbatim: LocalizationRuntime.t("Only latest 50 recorded file operations are shown", language: language))
                    .interfaceFont(size: 9)
                    .foregroundColor(palette.textMuted)
            }
            if hasOmittedPaths {
                Text(verbatim: LocalizationRuntime.t("Some recorded paths are unavailable or outside this project", language: language))
                    .interfaceFont(size: 9)
                    .foregroundColor(palette.textMuted)
            }
        }
    }
}

package struct RecordedFileJournalRow: View {
    package let row: PassiveRecordedFileJournal.Row
    package let language: AppLanguage
    package let palette: RecordedFileJournalPalette

    package var body: some View {
        let labels = RecordedFileJournalRowLabels(row: row, language: language)
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: labels.operation)
                .foregroundColor(palette.textSecondary)
            Text(verbatim: labels.path)
                .foregroundColor(palette.textPrimary)
                .lineLimit(2)
                .help(Text(verbatim: labels.path))
            Text(verbatim: labels.time)
                .foregroundColor(palette.textMuted)
            Text(verbatim: labels.message)
                .foregroundColor(palette.textMuted)
                .lineLimit(1)
            Text(verbatim: labels.sourceRole)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: labels.sourceTime)
                .foregroundColor(palette.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .interfaceFont(size: 9)
    }
}
